import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

import 'network_test.dart' show road, junction, hub;

const double dt = 1 / 60;

/// A city of [n] × [n] blocks [block] metres apart: every street a road
/// between junctions (lights where two-lane roads cross).
TrafficNetwork grid({int n = 3, double block = 90, int lanes = 1, JunctionControl control = JunctionControl.auto}) {
  final roads = <TrafficRoadInput>[];
  final junctions = <TrafficJunctionInput>[];
  Vector3 at(int i, int k) => Vector3(i * block, 0, k * block);
  for (var i = 0; i <= n; i++) {
    for (var k = 0; k <= n; k++) {
      junctions.add(junction(at(i, k), control: control));
      if (i < n) roads.add(road(at(i, k), at(i + 1, k), comp: Road3DComponent(lanesForward: lanes, lanesBackward: lanes)));
      if (k < n) roads.add(road(at(i, k), at(i, k + 1), comp: Road3DComponent(lanesForward: lanes, lanesBackward: lanes)));
    }
  }
  return TrafficNetwork.build(roads: roads, junctions: junctions);
}

/// The smallest gap between two cars on any one path (negative: they
/// overlap).
double tightest(TrafficSim sim) {
  var tight = double.infinity;
  for (final p in sim.network.paths) {
    final cars = sim.cars.where((c) => identical(c.path, p)).toList()..sort((a, b) => a.s.compareTo(b.s));
    for (var i = 1; i < cars.length; i++) {
      final gap = cars[i].s - cars[i - 1].s - cars[i].agent.halfLength - cars[i - 1].agent.halfLength;
      tight = math.min(tight, gap);
    }
  }
  return tight;
}

/// How many pairs of cars' footprints (2 m × 4.4 m rectangles, turned the
/// way they face, 0.2 m smaller all round) overlap now.
int touching(TrafficSim sim) {
  final poses = <(double, double, double, double)>[]; // x, z, forward x, forward z
  final p = Vector3.zero(), f = Vector3.zero();
  for (final c in sim.cars) {
    sim.poseOf(c, p, f);
    poses.add((p.x, p.z, f.x, f.z));
  }
  var n = 0;
  const hl = 2.2 - 0.2, hw = 1.0 - 0.2;
  bool separated((double, double, double, double) a, (double, double, double, double) b, double ax, double az) {
    // Project both rectangles on the axis (ax, az).
    double extent((double, double, double, double) r) {
      final fx = r.$3, fz = r.$4, rx = fz, rz = -fx;
      return (fx * ax + fz * az).abs() * hl + (rx * ax + rz * az).abs() * hw;
    }

    final d = ((a.$1 - b.$1) * ax + (a.$2 - b.$2) * az).abs();
    return d > extent(a) + extent(b);
  }

  for (var i = 0; i < poses.length; i++) {
    for (var k = i + 1; k < poses.length; k++) {
      final a = poses[i], b = poses[k];
      final dx = a.$1 - b.$1, dz = a.$2 - b.$2;
      if (dx * dx + dz * dz > 25) continue;
      if (separated(a, b, a.$3, a.$4) || separated(a, b, a.$4, -a.$3) || separated(a, b, b.$3, b.$4) || separated(a, b, b.$4, -b.$3)) continue;
      n++;
    }
  }
  return n;
}

void main() {
  test('a lone car speeds up to the limit and holds it', () {
    final net = TrafficNetwork.build(roads: [road(Vector3(0, 0, 0), Vector3(600, 0, 0))], junctions: const []);
    final sim = TrafficSim(net);
    final car = TrafficCar(halfLength: 2.2);
    sim.place(car, net.roads.single.forwardLanes.single, 10, 0);
    for (var i = 0; i < 60 * 20; i++) {
      sim.step(dt);
    }
    expect(car.speed, closeTo(13.9, 0.6));
    expect(car.s, greaterThan(200));
  });

  test('a car follows a slower one at a safe gap and never hits it', () {
    final net = TrafficNetwork.build(roads: [road(Vector3(0, 0, 0), Vector3(900, 0, 0))], junctions: const []);
    final sim = TrafficSim(net);
    final slow = TrafficCar(halfLength: 2.2, style: const TrafficDriverStyle(speedFactor: 0.5));
    final fast = TrafficCar(halfLength: 2.2, id: 1);
    final lane = net.roads.single.forwardLanes.single;
    sim
      ..place(slow, lane, 80, 7)
      ..place(fast, lane, 10, 14);
    var tight = double.infinity;
    for (var i = 0; i < 60 * 40; i++) {
      sim.step(dt);
      tight = math.min(tight, slow.s - fast.s - 4.4);
    }
    expect(tight, greaterThan(1.5));
    expect(fast.speed, closeTo(slow.speed, 0.3));
    expect(slow.s - fast.s - 4.4, inInclusiveRange(4, 20), reason: 'about the headway at ~7 m/s');
  });

  test('a car stops at a red light and goes on green', () {
    final o = Vector3.zero();
    final net = TrafficNetwork.build(
      roads: [
        road(Vector3(-120, 0, 0), o, comp: Road3DComponent(lanesForward: 2, lanesBackward: 2)),
        road(o, Vector3(120, 0, 0), comp: Road3DComponent(lanesForward: 2, lanesBackward: 2)),
        road(Vector3(0, 0, -120), o, comp: Road3DComponent(lanesForward: 2, lanesBackward: 2)),
        road(o, Vector3(0, 0, 120), comp: Road3DComponent(lanesForward: 2, lanesBackward: 2)),
      ],
      junctions: [junction(o, control: JunctionControl.lights)],
    );
    final j = hub(net);
    final lane = net.roads.first.forwardLanes.first;
    final a = lane.endApproach!;
    // Red for it: the other phase showing.
    j.signals!.time = j.signals!.startOf(a.phase == 0 ? 1 : 0) + 0.1;
    expect(j.signalFor(a), SignalState.red);
    final sim = TrafficSim(net);
    final car = TrafficCar(halfLength: 2.2);
    sim.place(car, lane, 20, 12);
    var waited = 0.0;
    while (j.signalFor(a) != SignalState.green) {
      sim.step(dt);
      if (car.speed < 0.1) waited += dt;
    }
    expect(identical(car.path, lane), isTrue, reason: 'still before the junction');
    expect(car.s + car.agent.halfLength, lessThanOrEqualTo(lane.stopLine + 0.05));
    expect(car.s + car.agent.halfLength, greaterThan(lane.stopLine - 3));
    expect(waited, greaterThan(1));
    for (var i = 0; i < 60 * 10; i++) {
      sim.step(dt);
    }
    expect(identical(car.path, lane), isFalse, reason: 'through on green');
  });

  test('on a minor road a car waits for the main road to clear', () {
    final o = Vector3.zero();
    final net = TrafficNetwork.build(
      roads: [
        road(Vector3(-200, 0, 0), o, comp: Road3DComponent(rank: 1)),
        road(o, Vector3(200, 0, 0), comp: Road3DComponent(rank: 1)),
        road(Vector3(0, 0, 100), o),
      ],
      junctions: [junction(o)],
    );
    final j = hub(net);
    final minor = j.approaches.firstWhere((a) => a.minor).incoming.single;
    final main = net.roads.first.forwardLanes.single;
    final sim = TrafficSim(net);
    final waiting = TrafficCar(halfLength: 2.2);
    final passing = TrafficCar(halfLength: 2.2, id: 1);
    sim.place(waiting, minor, minor.length - 15, 6);
    // Main-road car arriving at speed, a few seconds off.
    sim.place(passing, main, main.length - 45, 13);
    // Make the minor car turn across the main road's lane.
    waiting.agent.planned = minor.next.firstWhere((c) => c.conflicts.any((k) => identical(k.other.from, main)));
    var waitedAtLine = false;
    var tight = double.infinity;
    for (var i = 0; i < 60 * 15; i++) {
      sim.step(dt);
      if (identical(waiting.path, minor) && waiting.speed < 0.2 && !identical(passing.path, main)) waitedAtLine = true;
      if (identical(passing.path, main) && waiting.path!.kind == TrafficPathKind.connection) {
        fail('pulled out in front of the main-road car');
      }
      final p = Vector3.zero(), q = Vector3.zero(), f = Vector3.zero();
      sim.poseOf(waiting, p, f);
      sim.poseOf(passing, q, f);
      tight = math.min(tight, p.distanceTo(q));
    }
    expect(waitedAtLine || tight > 6, isTrue);
    expect(identical(waiting.path, minor), isFalse, reason: 'went once it was clear');
    expect(tight, greaterThan(3.5), reason: 'never touched');
  });

  test('behind a slow car on a two-lane road, a car changes lanes and passes', () {
    final net = TrafficNetwork.build(
      roads: [road(Vector3(0, 0, 0), Vector3(1200, 0, 0), comp: Road3DComponent(lanesForward: 2, lanesBackward: 0))],
      junctions: const [],
    );
    final r = net.roads.single;
    final sim = TrafficSim(net);
    final slow = TrafficCar(halfLength: 2.2, style: const TrafficDriverStyle(speedFactor: 0.45));
    final fast = TrafficCar(halfLength: 2.2, id: 1, style: const TrafficDriverStyle(speedFactor: 1.05));
    sim
      ..place(slow, r.forwardLanes[0], 60, 6)
      ..place(fast, r.forwardLanes[0], 10, 13);
    var changed = false;
    for (var i = 0; i < 60 * 40; i++) {
      sim.step(dt);
      if (!identical(fast.path, slow.path)) changed = true;
      expect(tightest(sim), greaterThan(0.5));
    }
    expect(changed, isTrue);
    expect(fast.s, greaterThan(slow.s + 10), reason: 'got past it');
  });

  test('stuck behind a wreck, a car honks, then goes round by the oncoming lane', () {
    final net = TrafficNetwork.build(roads: [road(Vector3(0, 0, 0), Vector3(800, 0, 0))], junctions: const []);
    final r = net.roads.single;
    final sim = TrafficSim(net);
    final wreck = TrafficAgent(halfLength: 2.2, obstacle: true)
      ..path = r.forwardLanes.single
      ..s = 120
      ..stuck = true;
    sim.obstacles.add(wreck);
    final car = TrafficCar(halfLength: 2.2);
    var honks = 0;
    sim
      ..onHorn = ((_) => honks++)
      ..place(car, r.forwardLanes.single, 40, 10);
    var minLateral = 0.0;
    for (var i = 0; i < 60 * 40; i++) {
      sim.step(dt);
      minLateral = math.min(minLateral, car.lateral);
      if (identical(car.path, wreck.path) && (car.s - wreck.s).abs() < 4.4) {
        expect(car.lateral.abs(), greaterThan(2.0), reason: 'beside it, not through it');
      }
    }
    expect(honks, greaterThanOrEqualTo(1));
    expect(car.s, greaterThan(wreck.s + 20));
    expect(minLateral.abs(), greaterThan(2.5));
    expect(car.lateral.abs(), lessThan(0.3), reason: 'back in its lane');
  });

  group('a city grid', () {
    for (final (lanes, seed) in [(1, 4), (2, 4), (1, 11), (2, 23)]) {
      test('$lanes lane(s) a way, seed $seed: 5 minutes of 60 cars, no one hits anyone and no one is stuck', () {
        final net = grid(lanes: lanes);
        final rng = math.Random(seed);
        final sim = TrafficSim(net, random: rng);
        final laneList = net.lanes.toList();
        var placed = 0;
        while (placed < 60) {
          final lane = laneList[rng.nextInt(laneList.length)];
          final s = 5 + rng.nextDouble() * (lane.length - 25);
          if (sim.cars.any((c) => identical(c.path, lane) && (c.s - s).abs() < 12)) continue;
          sim.place(TrafficCar(halfLength: 2.2, id: placed, style: TrafficDriverStyle.random(rng)), lane, s, 0);
          placed++;
        }
        final still = {for (final c in sim.cars) c: 0.0};
        var worst = 0.0;
        var tight = double.infinity;
        var travelled = 0.0;
        for (var i = 0; i < 60 * 300; i++) {
          sim.step(dt);
          for (final c in sim.cars) {
            still[c] = c.speed < 0.1 ? still[c]! + dt : 0;
            worst = math.max(worst, still[c]!);
            travelled += c.speed * dt;
          }
          if (i % 30 == 0) {
            tight = math.min(tight, tightest(sim));
            final hits = touching(sim);
            if (hits > 0) fail('$hits pair(s) of cars touching at ${sim.time.toStringAsFixed(1)} s');
          }
        }
        expect(sim.cars.where((c) => c.finished), isEmpty);
        expect(tight, greaterThan(0.3), reason: 'no two cars on a path overlapped');
        expect(worst, lessThan(70), reason: 'no car waited over a minute and ten');
        expect(travelled / 60, greaterThan(800), reason: 'each car drove on (metres, on average)');
      });
    }
  });
}
