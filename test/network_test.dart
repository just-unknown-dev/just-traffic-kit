import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

import 'sim_test.dart' show grid;

/// A straight road from [a] to [b], sampled every 5 m.
TrafficRoadInput road(Vector3 a, Vector3 b, {Road3DComponent? comp}) {
  final n = (a.distanceTo(b) / 5).ceil() + 1;
  final dir = (b - a)..normalize();
  // Right of the way it runs: forward × up, up being -Y.
  final right = dir.cross(Vector3(0, -1, 0))..normalize();
  return TrafficRoadInput(
    road: comp ?? Road3DComponent(),
    positions: [for (var i = 0; i < n; i++) a + (b - a) * (i / (n - 1))],
    rights: [for (var i = 0; i < n; i++) Vector3.copy(right)],
  );
}

/// The network's junction with settings (not a dead end).
TrafficJunction hub(TrafficNetwork net) => net.junctions.firstWhere((j) => j.comp != null);

TrafficJunctionInput junction(Vector3 at, {JunctionControl control = JunctionControl.auto}) =>
    TrafficJunctionInput(junction: Junction3DComponent(control: control), centre: at);

void main() {
  final o = Vector3.zero();

  test('a straight street is a few cross-sections, a bend as many as it needs', () {
    final world = World(context: EngineContext(extensions: [BuiltInComponents.extension])..install(TrafficKit.extension))..initialize();
    addTearDown(world.dispose);
    TrafficRoadInput of(List<Vector3> points) {
      final e = world.createEntityWithComponents([
        TransformComponent(position: Vector3(10, 0, 0)),
        Spline3DComponent(points: [for (final p in points) SplinePoint(position: p)]),
        Road3DComponent(),
      ]);
      return TrafficNetwork.gather(world).roads.firstWhere((r) => identical(r.entity, e));
    }

    final straight = of([o, Vector3(100, -2, 0), Vector3(200, -4, 0)]);
    expect(straight.positions.length, lessThanOrEqualTo(7));
    expect(straight.positions.first.distanceTo(Vector3(10, 0, 0)), lessThan(1e-9));
    expect(straight.positions.last.distanceTo(Vector3(210, -4, 0)), lessThan(1e-9));
    for (var i = 1; i < straight.positions.length; i++) {
      expect(straight.positions[i].distanceTo(straight.positions[i - 1]), lessThanOrEqualTo(48));
    }

    final spline = [o, Vector3(60, 0, 30), Vector3(80, 0, 90)];
    final bend = of(spline);
    expect(bend.rights, hasLength(bend.positions.length));
    expect(bend.positions.length, greaterThan(15));
    // Every point the spline has is on it still.
    final path = SplinePath.of(Spline3DComponent(points: [for (final p in spline) SplinePoint(position: p)]), perSegment: 12);
    for (final q in path.positions) {
      final p = q + Vector3(10, 0, 0);
      var nearest = double.infinity;
      for (var i = 1; i < bend.positions.length; i++) {
        final a = bend.positions[i - 1], way = bend.positions[i] - a;
        final t = ((p - a).dot(way) / way.lengthSquared).clamp(0.0, 1.0);
        nearest = math.min(nearest, p.distanceTo(a + way * t));
      }
      expect(nearest, lessThan(1.1e-3));
    }
  });

  group('a crossing of two streets', () {
    TrafficNetwork cross({JunctionControl control = JunctionControl.auto, DrivingSide side = DrivingSide.right, int lanes = 1}) {
      Road3DComponent r() => Road3DComponent(lanesForward: lanes, lanesBackward: lanes);
      return TrafficNetwork.build(
        roads: [
          road(Vector3(-60, 0, 0), o, comp: r()),
          road(o, Vector3(60, 0, 0), comp: r()),
          road(Vector3(0, 0, -60), o, comp: r()),
          road(o, Vector3(0, 0, 60), comp: r()),
        ],
        junctions: [junction(o, control: control)],
        side: side,
      );
    }

    test('four roads meet in one junction, each lane trimmed to its box', () {
      final net = cross();
      final j = hub(net);
      expect(j.approaches, hasLength(4));
      expect(j.box, closeTo(3.25 + 4, 1e-9), reason: 'its widest asphalt and its corners');
      for (final road in net.roads) {
        expect(road.end - road.start, closeTo(60 - 7.25, 1e-6));
        expect(road.forwardLanes, hasLength(1));
        expect(road.backwardLanes, hasLength(1));
      }
      expect(net.lanes, hasLength(8));
    });

    test('keeping right puts a lane the road runs along on its right', () {
      final net = cross();
      // The road from (-60, 0, 0) to the middle runs along +X: its right is -Z.
      final lane = net.roads.first.forwardLanes.single;
      final p = lane.positionAt(10, Vector3.zero());
      expect(p.z, closeTo(-1.625, 1e-9));
      final left = cross(side: DrivingSide.left).roads.first.forwardLanes.single;
      expect(left.positionAt(10, Vector3.zero()).z, closeTo(1.625, 1e-9));
    });

    test('every lane in has a straight, a near and a far turn; no U-turns', () {
      final net = cross();
      final j = hub(net);
      expect(j.connections, hasLength(12));
      for (final a in j.approaches) {
        final turns = a.incoming.single.next.map((c) => c.turn).toSet();
        expect(turns, {TurnKind.straight, TurnKind.near, TurnKind.far});
      }
    });

    test('a near turn when keeping right turns right', () {
      final net = cross();
      // Coming along +X (from the west): its right is -Z.
      final lane = net.roads.first.forwardLanes.single;
      final near = lane.next.firstWhere((c) => c.turn == TurnKind.near);
      final end = near.positionAt(near.length, Vector3.zero());
      expect(end.z, lessThan(-3));
      final far = lane.next.firstWhere((c) => c.turn == TurnKind.far);
      expect(far.positionAt(far.length, Vector3.zero()).z, greaterThan(3));
    });

    test('a far turn gives way to oncoming traffic going straight', () {
      final net = cross(control: JunctionControl.lights);
      final j = hub(net);
      final west = net.roads.first.forwardLanes.single; // into the junction along +X
      final east = net.roads[1].backwardLanes.single; // into the junction along -X
      final far = west.next.firstWhere((c) => c.turn == TurnKind.far);
      final oncoming = east.next.firstWhere((c) => c.turn == TurnKind.straight);
      final conflict = far.conflicts.firstWhere((c) => identical(c.other, oncoming));
      expect(conflict.yields, isTrue);
      expect(oncoming.conflicts.firstWhere((c) => identical(c.other, far)).yields, isFalse);
      expect(j.control, JunctionControl.lights);
    });

    test('every conflict has exactly one side giving way', () {
      for (final control in [JunctionControl.lights, JunctionControl.uncontrolled, JunctionControl.allWayStop]) {
        final net = cross(control: control, lanes: 2);
        for (final c in hub(net).connections) {
          for (final k in c.conflicts) {
            final back = k.other.conflicts.firstWhere((x) => identical(x.other, c));
            expect(k.yields != back.yields, isTrue, reason: '$control: $c and ${k.other}');
          }
        }
      }
    });

    test('lights let facing roads go together, then the crossing ones', () {
      final net = cross(control: JunctionControl.lights);
      final j = hub(net);
      final s = j.signals!;
      expect(s.phases, hasLength(2));
      final first = s.phases[0].moves.keys.toList();
      final second = s.phases[1].moves.keys.toList();
      expect(j.approaches[first[0]].direction.dot(j.approaches[first[1]].direction), lessThan(-0.9));
      expect(s.stateOf(first[0]), SignalState.green);
      expect(s.stateOf(second[0]), SignalState.red);
      s.advance(s.phases[0].green + 0.5);
      expect(s.stateOf(first[0]), SignalState.amber);
      s.advance(s.amber + s.allRed);
      expect(s.stateOf(first[0]), SignalState.red);
      expect(s.stateOf(second[0]), SignalState.green);
    });

    test('auto: four equal two-lane roads get lights, one-lane ones a four-way stop', () {
      expect(hub(cross(lanes: 2)).control, JunctionControl.lights);
      expect(hub(cross()).control, JunctionControl.allWayStop);
    });

    test('a stop line sits before the crossing', () {
      final net = cross();
      final a = hub(net).approaches.first;
      final lane = a.incoming.single;
      // Crossing 2.5 m wide, line 0.8 m before it.
      expect(lane.length - lane.stopLine, closeTo(2.5 + 0.8, 1e-9));
      expect(a.crosswalkTo - a.crosswalkFrom, closeTo(2.5, 1e-9));
    });

    test('two-lane roads: inner lanes turn far, outer near, both go straight', () {
      final net = cross(lanes: 2);
      final a = hub(net).approaches.first;
      final inner = a.incoming[0], outer = a.incoming[1];
      expect(inner.next.map((c) => c.turn).toSet(), {TurnKind.straight, TurnKind.far});
      expect(outer.next.map((c) => c.turn).toSet(), {TurnKind.straight, TurnKind.near});
      expect(identical(inner.outer, outer), isTrue);
      expect(identical(outer.inner, inner), isTrue);
    });
  });

  test('a road of a higher rank keeps going; the lower gives way', () {
    final main = Road3DComponent(rank: 1);
    final net = TrafficNetwork.build(
      roads: [
        road(Vector3(-60, 0, 0), o, comp: main),
        road(o, Vector3(60, 0, 0), comp: Road3DComponent(rank: 1)),
        road(Vector3(0, 0, 60), o),
      ],
      junctions: [junction(o)],
    );
    final j = hub(net);
    expect(j.control, JunctionControl.giveWay);
    final side = j.approaches.firstWhere((a) => a.rank == 0);
    expect(side.minor, isTrue);
    final turn = side.incoming.single.next.first;
    expect(turn.conflicts, isNotEmpty);
    expect(turn.conflicts.every((c) => c.yields), isTrue);
  });

  test("a road that just ends: its cars turn round", () {
    final net = TrafficNetwork.build(roads: [road(Vector3(0, 0, 0), Vector3(80, 0, 0))], junctions: const []);
    expect(net.junctions, hasLength(2));
    expect(net.junctions.every((j) => j.deadEnd), isTrue);
    final lane = net.roads.single.forwardLanes.single;
    final turn = lane.next.single;
    expect(turn.turn, TurnKind.uTurn);
    expect(identical(turn.to, net.roads.single.backwardLanes.single), isTrue);
  });

  test('two roads meeting end to end with no junction carry straight on', () {
    final net = TrafficNetwork.build(
      roads: [road(Vector3(0, 0, 0), Vector3(50, 0, 0)), road(Vector3(50, 0, 0), Vector3(100, 0, 0))],
      junctions: const [],
    );
    final lane = net.roads.first.forwardLanes.single;
    expect(lane.next.single.turn, TurnKind.straight);
    expect(identical(lane.next.single.to, net.roads.last.forwardLanes.single), isTrue);
  });

  test('a lane maps onto its neighbour and the oncoming lane at the same place', () {
    final net = TrafficNetwork.build(
      roads: [road(Vector3(0, 0, 0), Vector3(100, 0, 0), comp: Road3DComponent(lanesForward: 2))],
      junctions: const [],
    );
    final r = net.roads.single;
    final a = r.forwardLanes[0], b = r.forwardLanes[1], back = r.backwardLanes[0];
    expect(a.mapTo(b, 30), closeTo(30, 1e-9));
    final onBack = a.mapTo(back, 30);
    final p = a.positionAt(30, Vector3.zero()), q = back.positionAt(onBack, Vector3.zero());
    expect(p.x, closeTo(q.x, 1e-9));
  });

  test('the nearest lane to a point, and its side', () {
    final net = TrafficNetwork.build(roads: [road(Vector3(0, 0, 0), Vector3(100, 0, 0))], junctions: const []);
    final hit = net.nearestLane(Vector3(40, 0, -2))!;
    expect(hit.path.forward, isTrue);
    expect(hit.distance, closeTo(40, 1e-6));
    // The lane runs at z = -1.625; the point is 0.375 further to its right (-Z).
    expect(hit.side, closeTo(0.375, 1e-6));
  });

  test('a bend slows cars to what its curve allows', () {
    final lane = TrafficNetwork.build(roads: [road(Vector3(0, 0, 0), Vector3(100, 0, 0))], junctions: const []).roads.single.forwardLanes.single;
    expect(lane.curveSpeedAt(50), closeTo(lane.speedLimit, 1e-9));
    final net = TrafficNetwork.build(
      roads: [
        road(Vector3(-60, 0, 0), o),
        road(o, Vector3(60, 0, 0)),
        road(Vector3(0, 0, -60), o),
        road(o, Vector3(0, 0, 60)),
      ],
      junctions: [junction(o)],
    );
    final near = net.roads.first.forwardLanes.single.next.firstWhere((c) => c.turn == TurnKind.near);
    expect(near.curveSpeedAt(near.length / 2), lessThan(6));
  });

  group('walkways', () {
    TrafficNetwork cross({JunctionControl control = JunctionControl.lights}) => TrafficNetwork.build(
      roads: [
        road(Vector3(-60, 0, 0), o),
        road(o, Vector3(60, 0, 0)),
        road(Vector3(0, 0, -60), o),
        road(o, Vector3(0, 0, 60)),
      ],
      junctions: [junction(o, control: control)],
    );

    test('a crossing of four streets: two sidewalks each, four zebras, four corners', () {
      final net = cross();
      int count(WalkwayKind k) => net.walkways.where((w) => w.kind == k).length;
      expect(count(WalkwayKind.sidewalk), 8);
      expect(count(WalkwayKind.crossing), 4);
      expect(count(WalkwayKind.corner), 4);
      // At the junction every node joins its sidewalk, its zebra and its corner.
      final atJunction = net.walkNodes.where((n) => n.position.length < 12).toList();
      expect(atJunction, hasLength(8));
      for (final n in atJunction) {
        expect(n.ways.map((w) => w.kind).toSet(), {WalkwayKind.sidewalk, WalkwayKind.crossing, WalkwayKind.corner});
      }
    });

    test('sidewalks run along the kerb, raised by it; zebras sit on the crossing', () {
      final net = cross();
      final side = net.walkways.firstWhere((w) => w.kind == WalkwayKind.sidewalk);
      final p = side.positionAt(side.length / 2, Vector3.zero());
      // Half the asphalt (3.25) and half the sidewalk (1.25) out, a kerb up.
      expect(math.min(p.x.abs(), p.z.abs()), closeTo(3.25 + 1.25, 1e-6));
      expect(p.y, closeTo(-0.15, 1e-9));
      final zebra = net.walkways.firstWhere((w) => w.kind == WalkwayKind.crossing);
      final mid = zebra.positionAt(zebra.length / 2, Vector3.zero());
      // Over the road at the crossing's middle: the box (7.25) and half of 2.5.
      expect(math.max(mid.x.abs(), mid.z.abs()), closeTo(7.25 + 1.25, 0.05));
      expect(mid.y, closeTo(0, 1e-9));
    });

    test('a corner walk keeps to the sidewalk, never on the asphalt', () {
      final net = cross();
      for (final w in net.walkways.where((w) => w.kind == WalkwayKind.corner)) {
        for (var s = 0.0; s <= w.length; s += 0.25) {
          final p = w.positionAt(s, Vector3.zero());
          // Off both roads' asphalt (3.25 each side of the axes).
          expect(p.x.abs() > 3.4 && p.z.abs() > 3.4, isTrue, reason: '$w at ${p.x.toStringAsFixed(2)}, ${p.z.toStringAsFixed(2)}');
        }
      }
    });

    test('every walkway joins the rest: one walkable city', () {
      final net = grid();
      final seen = <WalkNode>{net.walkNodes.first};
      final todo = [net.walkNodes.first];
      while (todo.isNotEmpty) {
        final n = todo.removeLast();
        for (final w in n.ways) {
          final m = w.otherEnd(n);
          if (seen.add(m)) todo.add(m);
        }
      }
      expect(seen.length, net.walkNodes.length);
    });

    test('under lights, people may cross a road only while it has red long enough', () {
      final net = cross();
      final j = hub(net);
      final zebra = net.walkways.firstWhere((w) => w.kind == WalkwayKind.crossing);
      final a = zebra.approach!;
      final s = j.signals!;
      final other = (a.phase + 1) % s.phases.length;
      s.time = s.startOf(a.phase) + 1; // its road green
      expect(zebra.walkSignal(6), isFalse);
      s.time = s.startOf(other) + 1; // red, a whole phase to go
      expect(zebra.walkSignal(6), isTrue);
      s.time = s.startOf(other) + s.phases[other].green + s.amber + s.allRed - 3; // red, green soon
      expect(zebra.walkSignal(6), isFalse);
      // Without lights, always (people look for a gap).
      final stops = net.walkways.firstWhere((w) => w.kind == WalkwayKind.crossing);
      expect(TrafficNetwork.build(roads: [road(Vector3(-60, 0, 0), o), road(o, Vector3(60, 0, 0)), road(o, Vector3(0, 0, 60))], junctions: [junction(o)])
          .walkways.where((w) => w.kind == WalkwayKind.crossing).every((w) => w.walkSignal(6)), isTrue);
      expect(stops.signalled, isTrue);
    });
  });
}
