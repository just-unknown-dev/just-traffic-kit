// The Traffic designer's Road tool in the editor: drawing roads, the roads
// they cross split with junctions, all one undo step.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_game_engine_editor/just_game_engine_editor.dart';
import 'package:just_traffic_kit/editor.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EditorScope scope;
  late OrbitFlyEditorView view;
  late LevelDesignerSession session;

  setUp(() {
    final world = World()..initialize();
    Graphics3D.registerDefinitions(world.context);
    world.context
      ..install(Physics3D())
      ..install(TrafficKit.extension);
    scope = EditorScope(world: world, modules: [TrafficModule()], builtIns: const [BuiltInEditorModule.new]);
    addTearDown(scope.dispose);
    scope.sceneState.openScene(EditorScene(name: 'city', mode: SceneMode.threeD));
    scope.selectDesigner('just_traffic_kit');
    view = OrbitFlyEditorView.of(OutputCamera(viewportSize: const Size(600, 600)))
      ..viewportSize = const Size(600, 600)
      ..pivot.setValues(0, 0, 0)
      ..distance = 140
      ..yaw = 0.2
      ..pitch = -1.2;
    view.sync();
    session = LevelDesignerSession(
      scope: scope,
      onDuplicate: () {},
      onDelete: () {},
      onArray: (_, _) {},
      readModifiers: () => const ModifierKeys(),
      camera: () => view,
    );
    addTearDown(session.dispose);
    session.controller.snapEnabled.value = false;
  });

  Offset at(Vector3 p) => view.projectToScreen(p)!;
  void click(Vector3 p) {
    session.onPointerDown(Offset.zero, 32, screen: at(p), canvasSize: const Size(600, 600));
    session.onPointerUp(Offset.zero, 32, screen: at(p), canvasSize: const Size(600, 600));
  }

  void drawRoad(List<Vector3> points, {RoadPreset preset = RoadPreset.street}) {
    session.setTool(RoadTool.toolId);
    (session.tools.byId(RoadTool.toolId)! as RoadTool).preset.value = preset;
    points.forEach(click);
    expect(session.handleKey(LogicalKeyboardKey.enter, gridSize: 32), isTrue);
  }

  List<Entity> roads() => [for (final e in scope.world.entities) if (e.hasComponent<Road3DComponent>()) e];
  List<Entity> junctions() => [for (final e in scope.world.entities) if (e.hasComponent<Junction3DComponent>()) e];

  test('a street drawn: one solid road on the ground, one undo step', () {
    drawRoad([Vector3(-30, 0, 0), Vector3(30, 0, 0)]);
    final road = roads().single;
    expect(road.getComponent<Road3DComponent>()!.lanesForward, 1);
    final t = road.getComponent<TransformComponent>()!.position;
    expect([t.x, t.y, t.z], [closeTo(-30, 0.5), closeTo(-RoadTool.lift, 1e-6), closeTo(0, 0.5)]);
    expect(road.getComponent<Collider3DComponent>()!.shape, Collider3DShape.matchShape);
    expect(road.getComponent<RigidBody3DComponent>()!.bodyType, Body3DType.static);
    expect(junctions(), isEmpty);
    expect(scope.history.undoEntries, hasLength(1));
    scope.history.undo();
    expect(roads(), isEmpty);
  });

  test('a road across an avenue: both split, a junction where they cross; undo brings the avenue back', () {
    drawRoad([Vector3(-50, 0, 0), Vector3(50, 0, 0)], preset: RoadPreset.avenue);
    final avenue = roads().single;
    avenue.getComponent<Road3DComponent>()!.arrowsAtEnd = [TrafficMoves.left, TrafficMoves.straight];
    drawRoad([Vector3(0, 0, -40), Vector3(0, 0, 40)]);
    expect(roads(), hasLength(4), reason: 'the street in two, the avenue in two');
    expect(roads().any((e) => identical(e, avenue)), isFalse, reason: 'the avenue made pieces');
    final j = junctions().single.getComponent<TransformComponent>()!.position;
    expect(j.x.abs() + j.z.abs(), lessThan(0.6));
    // The avenue's pieces keep its settings; the far one its arrows at its end.
    final halves = roads().where((e) => e.getComponent<Road3DComponent>()!.lanesForward == 2).toList();
    expect(halves, hasLength(2));
    expect(halves.where((e) => e.getComponent<Road3DComponent>()!.arrowsAtEnd.isNotEmpty), hasLength(1));
    // Traffic drives it: one junction of four roads.
    final g = TrafficNetwork.gather(scope.world);
    final net = TrafficNetwork.build(roads: g.roads, junctions: g.junctions, side: g.side);
    expect(net.junctions.where((x) => x.comp != null).single.approaches, hasLength(4));
    expect(scope.history.undoEntries, hasLength(2));
    scope.history.undo();
    expect(roads(), hasLength(1));
    expect(roads().single.getComponent<Road3DComponent>()!.arrowsAtEnd, [TrafficMoves.left, TrafficMoves.straight]);
    expect(junctions(), isEmpty);
    scope.history.redo();
    expect(roads(), hasLength(4));
    expect(junctions(), hasLength(1));
  });

  test("a road ending on another's middle: a T", () {
    drawRoad([Vector3(-50, 0, 0), Vector3(50, 0, 0)]);
    drawRoad([Vector3(10, 0, 40), Vector3(10, 0, 0.5)]);
    expect(roads(), hasLength(3));
    expect(junctions(), hasLength(1));
  });

  test('a point clicked near a junction snaps to its middle', () {
    final junction = scope.world.createEntityWithComponents([
      TransformComponent(position: Vector3(20, -RoadTool.lift, 20)),
      Junction3DComponent(),
    ], name: 'Junction');
    drawRoad([Vector3(22.5, 0, 18), Vector3(-30, 0, 20)]);
    final road = roads().single;
    expect(road.getComponent<TransformComponent>()!.position.distanceTo(junction.getComponent<TransformComponent>()!.position), lessThan(1e-6));
    expect(junctions(), hasLength(1), reason: 'no new one');
  });
}
