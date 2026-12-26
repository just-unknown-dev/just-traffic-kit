// What roads and junctions cost to draw: one mesh each however many colours
// they have (and one of what casts shadows), the colours in its vertices;
// a light changing makes none of it again.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_graphics_engine/just_graphics_engine.dart' show NullGpuDevice, rendererNullShaders;
import 'package:just_traffic_kit/just_traffic_kit.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Engine engine;
  late Graphics3D service;
  final view = FrameView()
    ..viewportSize = const ui.Size(640, 360)
    ..isPlanar = false;

  setUp(() async {
    service = Graphics3D(device: NullGpuDevice(shaders: rendererNullShaders));
    engine = Engine(
      config: EngineConfig(extensions: [WorldBuilderKit.extension, TrafficKit.extension], services: [service]),
    );
    await engine.initialize();
    final world = engine.world;
    world.addSystem(TrafficSystem());
    world.createEntityWithComponents([TransformComponent(), TrafficSettings3DComponent()], name: 'Traffic');
    // A crossing of four roads under lights.
    world.createEntityWithComponents([TransformComponent(), Junction3DComponent(control: JunctionControl.lights)], name: 'Junction');
    for (final to in [Vector3(80, 0, 0), Vector3(-80, 0, 0), Vector3(0, 0, 80), Vector3(0, 0, -80)]) {
      world.createEntityWithComponents([
        TransformComponent(),
        Spline3DComponent(points: [SplinePoint(position: Vector3.zero()), SplinePoint(position: to)], interpolation: SplineInterpolation.linear),
        Road3DComponent(lanesForward: 2, lanesBackward: 2, streetLights: 30),
      ], name: 'Road');
    }
    world.update(1 / 60);
  });
  tearDown(() => engine.dispose());

  List<MeshInstance> drawn() {
    service.sceneRenderer.update(view);
    return List.of(service.sceneRenderer.scene.instances);
  }

  test('each road and junction: one mesh, and one of what casts shadows', () {
    final roads = [for (final e in engine.world.query(const [Road3DComponent])) e.getComponent<Road3DComponent>()!.mesh!];
    final junction = engine.world.query(const [Junction3DComponent]).single.getComponent<Junction3DComponent>()!.mesh!;
    final meshes = [...roads, junction];
    // More colours than meshes, or this shows nothing.
    expect(roads.first.parts.length, greaterThan(4));
    final instances = drawn();
    expect(instances, hasLength(meshes.length * 2));
    expect(instances.where((i) => i.castShadows), hasLength(meshes.length));
    // Nothing lost.
    expect(
      instances.fold(0, (n, i) => n + i.primitive.indexCount ~/ 3),
      meshes.fold(0, (n, m) => n + m.triangleCount),
    );
    // One material for all: they differ in their vertices alone.
    expect(instances.map((i) => i.material).toSet(), hasLength(1));
    expect(instances.first.material.data.baseColor, (1.0, 1.0, 1.0, 1.0));
  });

  test('posts are drawn as far off as their lamps, the road itself always', () {
    for (final i in drawn()) {
      if (!i.castShadows) {
        expect(i.lod?.cullScreenSize ?? 0, 0);
        continue;
      }
      // Its bounding sphere's share of a view 60 degrees high, 500 m off.
      final radius = (i.bounds.max - i.bounds.min).length / 2;
      expect(i.lod!.cullScreenSize, closeTo(radius * math.sqrt(3) / 500, 1e-9));
    }
    for (final b in service.sceneRenderer.scene.batches) {
      expect(b.maxDistance, lessThanOrEqualTo(500));
    }
  });

  test("a part's colour is in its vertices, as light mixes it", () {
    final mesh = engine.world.query(const [Road3DComponent]).first.getComponent<Road3DComponent>()!.mesh!;
    final flat = mesh.parts.where((p) => !p.shadows && p.triangleCount > 0).toList();
    final wanted = <(double, double, double), int>{};
    for (final p in flat) {
      final (r, g, b) = LinearColor.of(p.color);
      wanted.update((r, g, b), (n) => n + p.vertexCount, ifAbsent: () => p.vertexCount);
    }
    final vertices = flat.fold(0, (n, p) => n + p.vertexCount);
    final data = drawn().map((i) => i.primitive.data!).firstWhere((d) => d.vertexCount == vertices);
    final seen = <(double, double, double), int>{};
    for (var v = 0; v < data.vertexCount; v++) {
      final o = v * kVertexFloats + 12;
      final c = wanted.keys.firstWhere(
        (k) => (k.$1 - data.vertices[o]).abs() < 1e-6 && (k.$2 - data.vertices[o + 1]).abs() < 1e-6 && (k.$3 - data.vertices[o + 2]).abs() < 1e-6,
      );
      expect(data.vertices[o + 3], 1);
      seen.update(c, (n) => n + 1, ifAbsent: () => 1);
    }
    expect(seen, wanted);
  });

  test('a light changing keeps the meshes', () {
    final before = drawn().map((i) => i.primitive).toSet();
    final lamps = service.sceneRenderer.scene.batches.map((b) => b.material).toSet();
    var changed = false;
    for (var i = 0; i < 60 * 40 && !changed; i++) {
      engine.world.update(1 / 60);
      if (i % 30 != 0) continue;
      expect(drawn().map((i) => i.primitive).toSet(), before);
      changed = !lamps.containsAll(service.sceneRenderer.scene.batches.map((b) => b.material));
    }
    expect(changed, isTrue, reason: 'the lights changed');
  });
}
