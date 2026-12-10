import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

import '../drive/traffic_cars.dart';
import '../drive/traffic_system.dart';
import '../network/traffic_signals.dart';
import '../roads/traffic_components.dart';
import 'road_mesh.dart';

/// Plain materials by colour, made on one renderer's device.
final class _Materials {
  final Map<int, GpuMaterial> _byKey = {};
  ModelUploader? _uploader;

  GpuMaterial of(RenderProviderContext context, Color color, {double emissive = 0}) {
    if (!identical(_uploader, context.uploader)) {
      _byKey.clear();
      _uploader = context.uploader;
    }
    final key = color.toARGB32() ^ (emissive > 0 ? 0x5A5A5A5A ^ (emissive * 16).round() : 0);
    return _byKey[key] ??= context.uploader.material(_data(color, emissive));
  }

  static Material3DData _data(Color color, double emissive) {
    final (r, g, b) = LinearColor.of(color);
    return Material3DData(
      baseColor: (r, g, b, 1),
      metallic: 0,
      roughness: 0.9,
      doubleSided: true,
      emissive: (r * emissive, g * emissive, b * emissive),
    );
  }
}

GpuPrimitive _upload(RenderProviderContext context, RoadMeshPart part) => context.uploader.uploadPrimitive(
  Shape3DMesh(positions: part.positions, normals: part.normals, uvs: part.uvs, indices: part.indices).toPrimitive(),
);

/// A unit square facing +Z, made once a renderer's device.
final class _Lamp {
  GpuPrimitive? _quad;
  ModelUploader? _on;

  GpuPrimitive of(RenderProviderContext context) {
    if (_quad != null && identical(_on, context.uploader)) return _quad!;
    _on = context.uploader;
    return _quad = context.uploader.uploadPrimitive(
      Shape3DMesh(
        positions: Float32List.fromList([-0.5, -0.5, 0, 0.5, -0.5, 0, 0.5, 0.5, 0, -0.5, 0.5, 0]),
        normals: Float32List.fromList([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]),
        uvs: Float32List.fromList([0, 0, 1, 0, 1, 1, 0, 1]),
        // Its front towards +Z (wound as the engine's axes want it).
        indices: Uint32List.fromList([0, 2, 1, 0, 3, 2]),
      ).toPrimitive(),
    );
  }
}

/// A road's or junction's still parts, uploaded once a mesh and device.
typedef _Uploaded = (RoadMeshData, ModelUploader, List<(GpuPrimitive, RoadMeshPart)>);

List<(GpuPrimitive, RoadMeshPart)> _partsOf(Expando<_Uploaded> cache, Object owner, RoadMeshData mesh, RenderProviderContext context) {
  var parts = cache[owner];
  if (parts == null || !identical(parts.$1, mesh) || !identical(parts.$2, context.uploader)) {
    parts = (mesh, context.uploader, [
      for (final part in mesh.parts)
        if (part.triangleCount > 0) (_upload(context, part), part),
    ]);
    cache[owner] = parts;
  }
  return parts.$3;
}

/// Draws a [Road3DComponent]: the asphalt, sidewalks, kerbs and markings the
/// traffic system made for it, and its street lamps, lit while the level's
/// lights are on.
final class RoadRenderProvider extends RenderProvider<Road3DComponent> {
  RoadRenderProvider();

  final _Materials _materials = _Materials();
  final _Lamp _lamp = _Lamp();
  final Expando<_Uploaded> _uploaded = Expando();

  @override
  Object? revisionOf(Road3DComponent road) => (road.mesh, road.lit);

  @override
  void build(RenderProviderContext context, Entity entity, Road3DComponent road, RenderProviderOutput out) {
    final mesh = road.mesh;
    if (mesh == null) return;
    // The road once, not again each time its lamps go on or off.
    for (final (primitive, part) in _partsOf(_uploaded, road, mesh, context)) {
      out.addMesh(primitive, _materials.of(context, part.color, emissive: part.emissive), castShadows: part.shadows);
    }
    if (mesh.lamps.isEmpty) return;
    final color = road.lit ? RoadMeshes.streetLit : RoadMeshes.streetDark;
    out.addBatch(
      _lamp.of(context),
      _materials.of(context, color, emissive: road.lit ? 5 : 0),
      [for (final slot in mesh.lamps) slot.local],
      castShadows: false,
      maxDistance: 500,
    );
  }
}

/// What a walk light shows.
enum _Walk { stop, walk, dark }

/// Draws a [Junction3DComponent]: its asphalt and corners, its traffic and
/// walk lights (their lamps as the lights show now) and signs.
final class JunctionRenderProvider extends RenderProvider<Junction3DComponent> {
  JunctionRenderProvider();

  final _Materials _materials = _Materials();
  final _Lamp _lamp = _Lamp();
  final Expando<_Uploaded> _uploaded = Expando();

  @override
  Object? revisionOf(Junction3DComponent junction) => (junction.mesh, _lights(junction));

  /// What the lights show, one number: each approach's lamps and its walk
  /// light.
  static int _lights(Junction3DComponent junction) {
    final live = junction.live;
    final signals = live?.signals;
    if (live == null || signals == null) return 0;
    var key = 1;
    for (final a in live.approaches) {
      key = (key * 3 + signals.stateOf(a.index).index) * 3 + _walk(signals, a.index).index;
    }
    return key;
  }

  /// What a walk light over approach [approach]'s road shows: walk while
  /// it has red long enough to cross, don't walk flashing as its green
  /// nears, don't walk.
  static _Walk _walk(TrafficSignals signals, int approach) {
    if (signals.stateOf(approach) != SignalState.red) return _Walk.stop;
    if (signals.untilGreen(approach) > 5) return _Walk.walk;
    return (signals.time * 2).floor().isEven ? _Walk.stop : _Walk.dark;
  }

  @override
  void build(RenderProviderContext context, Entity entity, Junction3DComponent junction, RenderProviderOutput out) {
    final mesh = junction.mesh;
    if (mesh == null) return;
    // The still parts once, not again each time a light changes.
    for (final (primitive, part) in _partsOf(_uploaded, junction, mesh, context)) {
      out.addMesh(primitive, _materials.of(context, part.color, emissive: part.emissive), castShadows: part.shadows);
    }
    if (mesh.lamps.isEmpty) return;
    final quad = _lamp.of(context);
    final signals = junction.live?.signals;
    final groups = <(LampKind, int, bool), List<Matrix4>>{};
    for (final slot in mesh.lamps) {
      final bool lit;
      switch (slot.kind) {
        case LampKind.signal:
          final state = signals?.stateOf(slot.approach) ?? SignalState.red;
          lit = switch (state) {
            SignalState.red => slot.lamp == 0,
            SignalState.amber => slot.lamp == 1,
            SignalState.green => slot.lamp == 2,
          };
        case LampKind.walk:
          final walk = signals == null ? _Walk.stop : _walk(signals, slot.approach);
          lit = slot.lamp == 1 ? walk == _Walk.walk : walk == _Walk.stop;
        case LampKind.street:
          continue;
      }
      (groups[(slot.kind, slot.lamp, lit)] ??= []).add(slot.local);
    }
    for (final MapEntry(key: (kind, index, lit), value: locals) in groups.entries) {
      final color = kind == LampKind.walk
          ? (lit ? RoadMeshes.walkLit[index] : RoadMeshes.walkDark[index])
          : (lit ? RoadMeshes.lampLit[index] : RoadMeshes.lampDark[index]);
      out.addBatch(quad, _materials.of(context, color, emissive: lit ? 6 : 0), locals, castShadows: false, maxDistance: 400);
    }
  }
}

/// Draws every traffic car's lights, from the level's
/// [TrafficSettings3DComponent]: head and tail lights while the level's
/// lights are on, brake lights while a car brakes. One batch of each for
/// all the cars (a draw a light a car would cost far more), built again
/// each step while any shows.
final class CarLightsRenderProvider extends RenderProvider<TrafficSettings3DComponent> {
  CarLightsRenderProvider();

  final _Materials _materials = _Materials();
  final _Lamp _lamp = _Lamp();

  static const Color _head = Color(0xFFFFF4D6), _tail = Color(0xFFFF1E10);

  @override
  Object? revisionOf(TrafficSettings3DComponent settings) => settings.lightsRevision;

  @override
  void build(RenderProviderContext context, Entity entity, TrafficSettings3DComponent settings, RenderProviderOutput out) {
    final world = entity.world;
    final system = world?.getSystem<TrafficSystem>();
    if (system == null) return;
    final heads = <Matrix4>[], tails = <Matrix4>[], brakes = <Matrix4>[];
    // Into the settings entity's space.
    final toLocal = Matrix4.identity();
    entity.getComponent<TransformComponent>()?.localToWorldInto(toLocal);
    toLocal.invert();
    final carWorld = Matrix4.identity();
    void lights(Entity e, {required bool on, required bool braking, required Vector3 size, required Vector3 at}) {
      if (!on && !braking) return;
      final t = e.getComponent<TransformComponent>();
      if (t == null) return;
      t.localToWorldInto(carWorld);
      final m = toLocal * carWorld;
      // Its own lamps, or at the ends of its box. Its front is -Z; +Y is
      // down.
      final own = e.getComponent<CarLights3DComponent>();
      final x = size.x / 2 - 0.24;
      final head = own?.headlight ?? Vector3(x, at.y + size.y * 0.15, at.z - size.z / 2 - 0.03);
      final tail = own?.taillight ?? Vector3(x, at.y - size.y * 0.02, at.z + size.z / 2 + 0.03);
      final headSize = own?.headlightSize ?? Vector2(0.26, 0.13), tailSize = own?.taillightSize ?? Vector2(0.24, 0.12);
      for (final s in [-1.0, 1.0]) {
        if (on) heads.add(m * _lampAt(head.x * s, head.y, head.z, forward: true, w: headSize.x, h: headSize.y));
        (braking ? brakes : tails).add(m * _lampAt(tail.x * s, tail.y, tail.z, forward: false, w: tailSize.x, h: tailSize.y));
      }
    }

    for (final e in system.cars) {
      final car = e.getComponent<TrafficCar3DComponent>()!;
      lights(e, on: car.lightsOn, braking: car.braking, size: car.lightBox, at: car.lightBoxAt);
    }
    // The player's car (a wheeled vehicle traffic keeps clear of): lit with
    // the street, its brake lights as it brakes.
    for (final e in world!.query(const [TrafficObstacle3DComponent, WheeledVehicle3DComponent, TransformComponent])) {
      if (e.hasComponent<TrafficCar3DComponent>()) continue;
      final collider = e.getComponent<Collider3DComponent>();
      lights(
        e,
        on: settings.lightsOn,
        braking: e.getComponent<WheeledVehicle3DComponent>()!.brake > 0.1,
        size: collider?.size ?? Vector3(1.8, 1.2, 4.4),
        at: collider?.offset ?? Vector3(0, -0.8, 0),
      );
    }
    final quad = _lamp.of(context);
    for (final (list, color, glow) in [(heads, _head, 4.0), (tails, _tail, 1.6), (brakes, _tail, 7.0)]) {
      if (list.isEmpty) continue;
      out.addBatch(quad, _materials.of(context, color, emissive: glow), list, castShadows: false, maxDistance: 300);
    }
  }

  static Matrix4 _lampAt(double px, double py, double pz, {required bool forward, required double w, required double h}) {
    final m = Matrix4.identity()..setTranslationRaw(px, py, pz);
    // Facing -Z: turned half round the up axis.
    if (forward) m.rotateY(3.141592653589793);
    return m..scaleByDouble(w, h, 1, 1);
  }
}
