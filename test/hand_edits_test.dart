// What a level's author sets by hand at a junction and on a road's ends:
// turns banned, lanes' arrows, a zebra at one end and not the other, and the
// lights' own phases (protected turns, each phase its own green).

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

import 'network_test.dart' show hub, road;

const double dt = 1 / 30;

// Bearings of the crossing's roads from its middle: +Z is 0, +X 90.
const double north = 0, east = 90, south = 180, west = 270;

/// Four roads meeting at the origin, from the west, to the east, from the
/// south (-Z) and to the north (+Z); [roads] makes each one's settings.
TrafficNetwork cross({
  Road3DComponent Function(int i)? roads,
  Junction3DComponent? junction,
  DrivingSide side = DrivingSide.right,
}) {
  final o = Vector3.zero();
  Road3DComponent r(int i) => roads?.call(i) ?? Road3DComponent();
  return TrafficNetwork.build(
    roads: [
      road(Vector3(-80, 0, 0), o, comp: r(0)),
      road(o, Vector3(80, 0, 0), comp: r(1)),
      road(Vector3(0, 0, -80), o, comp: r(2)),
      road(o, Vector3(0, 0, 80), comp: r(3)),
    ],
    junctions: [TrafficJunctionInput(junction: junction ?? Junction3DComponent(), centre: o)],
    side: side,
  );
}

/// The turns out of [lane], by kind.
Map<TurnKind, List<TrafficPath>> turnsFrom(TrafficPath lane) {
  final out = <TurnKind, List<TrafficPath>>{};
  for (final c in lane.next) {
    (out[c.turn] ??= []).add(c);
  }
  return out;
}

void main() {
  test('each road is named by its bearing from the junction', () {
    final j = hub(cross());
    expect(j.approachAt(west)!.road.index, 0);
    expect(j.approachAt(east + 20)!.road.index, 1, reason: 'within reach');
    expect(j.approachAt(south)!.road.index, 2);
    expect(j.approachAt(north - 25)!.road.index, 3, reason: 'across 0');
    expect(j.approachAt(45), isNull, reason: 'between two roads: neither');
  });

  test('a banned turn is not made; the rest are', () {
    final net = cross(junction: Junction3DComponent(bans: [const TrafficRoadMoves(west, TrafficMoves.left)]));
    final j = hub(net);
    final fromWest = turnsFrom(j.approachAt(west)!.incoming.single);
    expect(fromWest.keys, unorderedEquals([TurnKind.straight, TurnKind.near]), reason: 'no left from the west');
    final fromSouth = turnsFrom(j.approachAt(south)!.incoming.single);
    expect(fromSouth.keys, unorderedEquals([TurnKind.straight, TurnKind.near, TurnKind.far]));
    // Keeping left, the same ban is the near turn.
    final left = hub(cross(side: DrivingSide.left, junction: Junction3DComponent(bans: [const TrafficRoadMoves(west, TrafficMoves.left)])));
    expect(turnsFrom(left.approachAt(west)!.incoming.single).keys, unorderedEquals([TurnKind.straight, TurnKind.far]));
  });

  test("lanes' arrows: which lane turns where, two lanes turning take two lanes", () {
    // Two lanes each way; from the west: the inner lane left only, the outer
    // straight or right. From the south: both lanes left.
    final net = cross(
      roads: (i) => Road3DComponent(
        lanesForward: 2,
        lanesBackward: 2,
        arrowsAtEnd: switch (i) {
          0 => [TrafficMoves.left, TrafficMoves.straight | TrafficMoves.right],
          2 => [TrafficMoves.left, TrafficMoves.left | TrafficMoves.straight],
          _ => [],
        },
      ),
    );
    final j = hub(net);
    final west_ = j.approachAt(west)!;
    expect(turnsFrom(west_.incoming[0]).keys, [TurnKind.far]);
    expect(turnsFrom(west_.incoming[1]).keys, unorderedEquals([TurnKind.straight, TurnKind.near]));
    final south_ = j.approachAt(south)!;
    final lefts = [for (final lane in south_.incoming) ...?turnsFrom(lane)[TurnKind.far]];
    expect(lefts, hasLength(2));
    // Into different lanes, inner into inner.
    final into = {for (final c in lefts) c.previous.single.laneIndex: c.next.single.laneIndex};
    expect(into, {0: 0, 1: 1});
    expect(turnsFrom(south_.incoming[1])[TurnKind.straight], hasLength(1));
    // A road with no arrows: picked as before.
    final north_ = j.approachAt(north)!;
    expect(turnsFrom(north_.incoming[0]).keys, unorderedEquals([TurnKind.far, TurnKind.straight]));
    expect(turnsFrom(north_.incoming[1]).keys, unorderedEquals([TurnKind.near, TurnKind.straight]));
  });

  test('a U-turn arrow lets a lane turn back at a junction', () {
    final net = cross(roads: (i) => Road3DComponent(arrowsAtEnd: i == 0 ? [TrafficMoves.left | TrafficMoves.uTurn] : []));
    final j = hub(net);
    expect(turnsFrom(j.approachAt(west)!.incoming.single).keys, unorderedEquals([TurnKind.far, TurnKind.uTurn]));
    expect(turnsFrom(j.approachAt(south)!.incoming.single).keys, isNot(contains(TurnKind.uTurn)));
  });

  test('a zebra at one end of a road and not the other', () {
    // The road to the east has no crossing at its start (at the junction).
    final net = cross(roads: (i) => Road3DComponent(crosswalkAtStart: i != 1));
    final j = hub(net);
    final e = j.approachAt(east)!, w = j.approachAt(west)!;
    expect(e.hasCrosswalk, isFalse);
    expect(w.hasCrosswalk, isTrue);
    expect(e.stopLine, closeTo(e.box + 1.0, 1e-9), reason: 'its stop line at the box');
    final crossings = net.walkways.where((x) => x.kind == WalkwayKind.crossing).toList();
    expect(crossings, hasLength(3));
    expect(crossings.any((x) => identical(x.approach, e)), isFalse);
    // Still one walkable city round the corner.
    final seen = <WalkNode>{};
    final todo = [net.walkways.first.start];
    while (todo.isNotEmpty) {
      final n = todo.removeLast();
      if (!seen.add(n)) continue;
      for (final w in n.ways) {
        todo
          ..add(w.start)
          ..add(w.end);
      }
    }
    expect(seen.length, net.walkNodes.length);
  });

  group('lights by hand', () {
    // Two lanes each way. Phase 1: west and east turn left (protected), 6 s.
    // Phase 2: west and east straight and right, 10 s. Phase 3: north and
    // south everything, 8 s.
    Junction3DComponent lights() => Junction3DComponent(
      control: JunctionControl.lights,
      amberTime: 3,
      allRedTime: 1,
      phases: [
        const TrafficLightPhase(green: 6, moves: [TrafficRoadMoves(west, TrafficMoves.left), TrafficRoadMoves(east, TrafficMoves.left)]),
        const TrafficLightPhase(green: 10, moves: [TrafficRoadMoves(west, TrafficMoves.straight | TrafficMoves.right), TrafficRoadMoves(east, TrafficMoves.straight | TrafficMoves.right)]),
        const TrafficLightPhase(green: 8, moves: [TrafficRoadMoves(north, TrafficMoves.all), TrafficRoadMoves(south, TrafficMoves.all)]),
      ],
    );
    TrafficNetwork net() => cross(roads: (_) => Road3DComponent(lanesForward: 2, lanesBackward: 2), junction: lights());

    test('each phase its own green; a protected left, then straight on', () {
      final j = hub(net());
      final s = j.signals!;
      final w = j.approachAt(west)!, n = j.approachAt(north)!;
      expect(s.phases, hasLength(3));
      expect(s.cycle, closeTo(6 + 10 + 8 + 3 * 4, 1e-9));
      s.time = 1;
      expect(j.signalFor(w, turn: TurnKind.far), SignalState.green);
      expect(j.signalFor(w, turn: TurnKind.straight), SignalState.red);
      expect(j.signalFor(n, turn: TurnKind.straight), SignalState.red);
      expect(j.signalFor(w), SignalState.green, reason: 'its main lamps: something of it goes');
      s.time = s.startOf(1) + 1;
      expect(j.signalFor(w, turn: TurnKind.far), SignalState.red);
      expect(j.signalFor(w, turn: TurnKind.straight), SignalState.green);
      s.time = s.startOf(2) + 1;
      expect(j.signalFor(n, turn: TurnKind.far), SignalState.green);
      expect(j.signalFor(w), SignalState.red);
      // How long to wait.
      s.time = s.startOf(1) + 1;
      expect(s.untilGreen(w.index, turn: TurnKind.far), closeTo(s.cycle - s.time, 1e-9), reason: "its left next comes round with phase 1");
      expect(s.untilGreen(n.index), closeTo(s.startOf(2) - s.time, 1e-9));
    });

    test('a turn green in the next phase too stays green across the change', () {
      final j = hub(
        cross(
          junction: Junction3DComponent(
            control: JunctionControl.lights,
            phases: [
              const TrafficLightPhase(green: 5, moves: [TrafficRoadMoves(west, TrafficMoves.straight | TrafficMoves.left)]),
              const TrafficLightPhase(green: 5, moves: [TrafficRoadMoves(west, TrafficMoves.straight), TrafficRoadMoves(east, TrafficMoves.all)]),
              const TrafficLightPhase(green: 5, moves: [TrafficRoadMoves(north, TrafficMoves.all), TrafficRoadMoves(south, TrafficMoves.all)]),
            ],
          ),
        ),
      );
      final s = j.signals!;
      final w = j.approachAt(west)!;
      s.time = 5 + 1; // phase 1's amber
      expect(j.signalFor(w, turn: TurnKind.straight), SignalState.green, reason: 'straight goes on in phase 2');
      expect(j.signalFor(w, turn: TurnKind.far), SignalState.amber);
      s.time = s.startOf(1) + 5 + 1; // phase 2's amber: straight ends
      expect(j.signalFor(w, turn: TurnKind.straight), SignalState.amber);
    });

    test('a car turning left waits through the straight-on phase, then turns', () {
      // One lane each way, the west road's only lane left only.
      final network = cross(
        roads: (i) => Road3DComponent(arrowsAtEnd: i == 0 ? [TrafficMoves.left] : []),
        junction: Junction3DComponent(
          control: JunctionControl.lights,
          phases: [
            const TrafficLightPhase(green: 10, moves: [TrafficRoadMoves(west, TrafficMoves.straight), TrafficRoadMoves(east, TrafficMoves.straight)]),
            const TrafficLightPhase(green: 8, moves: [TrafficRoadMoves(west, TrafficMoves.left), TrafficRoadMoves(east, TrafficMoves.left)]),
            const TrafficLightPhase(green: 8, moves: [TrafficRoadMoves(north, TrafficMoves.all), TrafficRoadMoves(south, TrafficMoves.all)]),
          ],
        ),
      );
      final j = hub(network);
      final lane = j.approachAt(west)!.incoming.single;
      final sim = TrafficSim(network);
      final car = TrafficCar(halfLength: 2.2);
      sim.place(car, lane, 30, 10);
      expect(car.agent.planned?.turn, TurnKind.far);
      // Through the straight-on phase: stopped at the line.
      while (j.signals!.phase == 0) {
        sim.step(dt);
      }
      expect(identical(car.path, lane), isTrue, reason: 'waited at its line');
      expect(car.speed, lessThan(0.2));
      for (var i = 0; i < 30 * 8; i++) {
        sim.step(dt);
      }
      expect(identical(car.path, lane), isFalse, reason: 'turned on its arrow');
    });
  });

  test('bans and phases are saved and read back', () {
    final ban = TrafficRoadMoves.fromJson(const TrafficRoadMoves(west, TrafficMoves.left | TrafficMoves.uTurn).toJson());
    expect(ban, const TrafficRoadMoves(west, TrafficMoves.left | TrafficMoves.uTurn));
    const phase = TrafficLightPhase(green: 7, moves: [TrafficRoadMoves(north, TrafficMoves.all), TrafficRoadMoves(south, TrafficMoves.straight)]);
    expect(TrafficLightPhase.fromJson(phase.toJson()), phase);
    expect(TrafficMoves.label(TrafficMoves.left | TrafficMoves.right), 'L R');
  });
}
