// A Junction's inspector card: its roads' lanes, bans and crossings, its
// lights' phases by hand; every change one undo step, and the network
// built again with it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_game_engine_editor/just_game_engine_editor.dart';
import 'package:just_traffic_kit/editor.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

/// A crossing of two avenues under lights at the origin, the traffic system
/// building it (paused, as in the editor).
(World, Junction3DComponent) crossing() {
  final world = World()..initialize();
  Graphics3D.registerDefinitions(world.context);
  world.context
    ..install(Physics3D())
    ..install(TrafficKit.extension);
  world.addSystem(TrafficSystem(quality: TrafficQuality.desktop));
  void road(Vector3 a, Vector3 b) => world.createEntityWithComponents([
    TransformComponent(),
    Spline3DComponent(points: [SplinePoint(position: a), SplinePoint(position: b)], interpolation: SplineInterpolation.linear),
    Road3DComponent(lanesForward: 2, lanesBackward: 2),
  ], name: 'Road');
  road(Vector3(-80, 0, 0), Vector3.zero());
  road(Vector3.zero(), Vector3(80, 0, 0));
  road(Vector3(0, 0, -80), Vector3.zero());
  road(Vector3.zero(), Vector3(0, 0, 80));
  final j = Junction3DComponent(control: JunctionControl.lights);
  world.createEntityWithComponents([TransformComponent(), j], name: 'Junction');
  world.update(0);
  return (world, j);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the edits', () {
    test('a ban toggled on and off, by its road', () {
      final (world, j) = crossing();
      final a = j.live!.approaches.first;
      JunctionEdits.toggleBan(j, a, TrafficMoves.left);
      expect(j.bans, [TrafficRoadMoves(JunctionEdits.savedBearing(a.bearing), TrafficMoves.left)]);
      JunctionEdits.toggleBan(j, a, TrafficMoves.uTurn);
      expect(j.bans.single.moves, TrafficMoves.left | TrafficMoves.uTurn);
      JunctionEdits.toggleBan(j, a, TrafficMoves.left | TrafficMoves.uTurn);
      expect(j.bans, isEmpty);
      world.update(0);
      expect(j.live!.approaches.first.incoming.first.next.map((c) => c.turn), contains(TurnKind.far));
      world.dispose();
    });

    test('an arrow set on one lane keeps what the others have', () {
      final (world, j) = crossing();
      final a = j.live!.approaches.first;
      expect(JunctionEdits.laneMoves(a, DrivingSide.right), [TrafficMoves.left | TrafficMoves.straight, TrafficMoves.straight | TrafficMoves.right]);
      JunctionEdits.toggleArrow(a, 0, TrafficMoves.straight, DrivingSide.right);
      final arrows = a.atRoadEnd ? a.road.comp.arrowsAtEnd : a.road.comp.arrowsAtStart;
      expect(arrows, [TrafficMoves.left, TrafficMoves.straight | TrafficMoves.right]);
      world.update(0);
      final again = j.live!.approaches.firstWhere((x) => TrafficBearing.apart(x.bearing, a.bearing) < 1);
      expect(again.incoming.first.next.map((c) => c.turn), [TurnKind.far], reason: 'its inner lane turns left only now');
      world.dispose();
    });

    test('phases by hand from the running ones; a move toggled in one', () {
      final (world, j) = crossing();
      final phases = JunctionEdits.phasesOf(j.live!, DrivingSide.right);
      expect(phases, hasLength(2));
      expect(phases.every((p) => p.moves.length == 2 && p.moves.every((m) => m.moves == TrafficMoves.all)), isTrue);
      j.phases = phases;
      final b = phases.first.moves.first.bearing;
      JunctionEdits.togglePhaseMove(j, 0, b, TrafficMoves.left);
      expect(j.phases.first.moves.firstWhere((m) => m.bearing == b).moves, TrafficMoves.all & ~TrafficMoves.left);
      world.update(0);
      final a = j.live!.approachAt(b)!;
      final s = j.live!.signals!..time = 1;
      expect(s.stateOf(a.index, turn: TurnKind.far), SignalState.red);
      expect(s.stateOf(a.index, turn: TurnKind.straight), SignalState.green);
      world.dispose();
    });
  });

  testWidgets('the card: a ban chip tapped is saved, one undo step; phases made editable', (tester) async {
    final (world, j) = crossing();
    final scope = EditorScope(world: world, modules: [TrafficModule()], builtIns: const [BuiltInEditorModule.new]);
    addTearDown(scope.dispose);
    scope.sceneState.openScene(EditorScene(name: 'city', mode: SceneMode.threeD));
    await tester.pumpWidget(
      EditorScopeProvider(
        scope: scope,
        child: MaterialApp(
          home: Material(child: SingleChildScrollView(child: SizedBox(width: 420, child: JunctionPanel(junction: j)))),
        ),
      ),
    );
    expect(find.text('Roads'), findsOneWidget);
    expect(find.text('Lights'), findsOneWidget);
    final first = j.live!.approaches.first;
    await tester.tap(find.byKey(Key('ban-${first.index}-L')));
    await tester.pump();
    expect(j.bans.single.moves, TrafficMoves.left);
    expect(scope.history.undoEntries, hasLength(1));
    scope.history.undo();
    expect(j.bans, isEmpty);
    await tester.tap(find.byKey(const Key('phases-by-hand')));
    await tester.pump();
    expect(j.phases, hasLength(2));
    world.update(0);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('add-phase')), findsOneWidget);
    expect(find.text('Phase 2'), findsOneWidget);
    expect(JunctionPanel.summaryOf(j), contains('2 phases by hand'));
    await tester.pumpWidget(const SizedBox());
    world.dispose();
  });
}
