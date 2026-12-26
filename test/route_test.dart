import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

import 'network_test.dart' show junction, road;
import 'sim_test.dart' show grid;

/// The way drives: each turn leaves the lane before it (or one beside it)
/// and enters the next.
void expectDrivable(TrafficRoute route) {
  final paths = route.paths;
  expect(paths.first.kind, TrafficPathKind.lane);
  expect(paths.last.kind, TrafficPathKind.lane);
  for (var i = 1; i < paths.length; i += 2) {
    expect(paths[i].kind, TrafficPathKind.connection);
    expect(paths[i].from, paths[i - 1]);
    final into = paths[i].to!, next = paths[i + 1];
    expect(into.road, next.road);
    expect(into.forward, next.forward);
  }
}

double along(List<Vector3> points) {
  var sum = 0.0;
  for (var i = 1; i < points.length; i++) {
    sum += points[i].distanceTo(points[i - 1]);
  }
  return sum;
}

void main() {
  final o = Vector3.zero();

  test('along one road, the way it drives and round the end for the other', () {
    final net = TrafficNetwork.build(roads: [road(Vector3(-100, 0, 0), Vector3(100, 0, 0))], junctions: const []);
    // Keeping right along +x is the −z side.
    final there = net.route(Vector3(-50, 0, -2), Vector3(50, 0, -2))!;
    expect(there.paths, hasLength(1));
    expect(there.length, closeTo(100, 1));
    final points = there.points();
    expect(points.first.x, closeTo(-50, 0.5));
    expect(points.last.x, closeTo(50, 0.5));
    expect(points.every((p) => p.z < 0), isTrue);
    // Back again: on the other side of the road.
    final back = net.route(Vector3(50, 0, -2), Vector3(-50, 0, -2))!;
    expect(back.points().every((p) => p.z > 0), isTrue);
    // Going the wrong way, but the end of the road is far: still turns.
    final long = TrafficNetwork.build(roads: [road(Vector3(-100, 0, 0), Vector3(600, 0, 0))], junctions: const []);
    expect(long.route(Vector3(50, 0, -2), Vector3(-50, 0, -2), going: Vector3(1, 0, 0))!.length, closeTo(100, 1));
    // Close to it: on, round, and back.
    final round = net.route(Vector3(95, 0, -2), Vector3(-50, 0, -2), going: Vector3(1, 0, 0))!;
    expect(round.paths.any((p) => p.turn == TurnKind.uTurn), isTrue);
    expectDrivable(round);
  });

  test('through a town, as short as its streets are, by turns there are', () {
    final net = grid();
    final lanes = net.lanes.toList();
    final random = math.Random(3);
    final a = Vector3.zero(), b = Vector3.zero();
    for (var i = 0; i < 40; i++) {
      final from = lanes[random.nextInt(lanes.length)], to = lanes[random.nextInt(lanes.length)];
      from.positionAt(from.length * random.nextDouble(), a);
      to.positionAt(to.length * random.nextDouble(), b);
      final route = net.route(a, b);
      expect(route, isNotNull, reason: '$a to $b');
      expectDrivable(route!);
      final points = route.points();
      expect(points.first.distanceTo(a), lessThan(8), reason: 'either side of the road');
      expect(points.last.distanceTo(b), lessThan(8));
      expect(along(points), closeTo(route.length, route.length * 0.05 + 8));
      // A grid's streets: no further than round its blocks.
      final blocks = (a.x - b.x).abs() + (a.z - b.z).abs();
      expect(route.length, lessThan(blocks * 1.1 + 330), reason: '$a to $b');
    }
  });

  test('the quicker way beats the shorter', () {
    Road3DComponent fast() => Road3DComponent(speedLimit: 30);
    Road3DComponent slow() => Road3DComponent(speedLimit: 5);
    final a = Vector3(0, 0, 0), b = Vector3(200, 0, 0), c = Vector3(100, 0, 100);
    final net = TrafficNetwork.build(
      roads: [
        road(Vector3(-50, 0, 0), a, comp: fast()),
        road(a, b, comp: slow()),
        road(a, c, comp: fast()),
        road(c, b, comp: fast()),
        road(b, Vector3(250, 0, 0), comp: fast()),
      ],
      junctions: [junction(a), junction(b), junction(c)],
    );
    final route = net.route(Vector3(-40, 0, 0), Vector3(240, 0, 0))!;
    expectDrivable(route);
    expect(route.points().any((p) => p.z > 80), isTrue);
  });

  test('none far from a road, or between towns with no road', () {
    final net = TrafficNetwork.build(
      roads: [road(o, Vector3(100, 0, 0)), road(Vector3(0, 0, 1000), Vector3(100, 0, 1000))],
      junctions: const [],
    );
    expect(net.route(o, Vector3(50, 0, 500)), isNull);
    expect(net.route(o, Vector3(50, 0, 1000)), isNull);
    expect(net.route(Vector3(50, 0, 60), Vector3(90, 0, 0)), isNotNull);
  });

  test('a big city takes a moment', () {
    final net = grid(n: 24);
    final a = Vector3.zero(), b = Vector3.zero();
    final lanes = net.lanes.toList();
    lanes.first.positionAt(5, a);
    lanes.last.positionAt(5, b);
    net.route(a, b);
    final watch = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      net.route(a, b);
    }
    final ms = watch.elapsedMicroseconds / 20000;
    // ignore: avoid_print
    print('ROUTE ${net.roads.length} roads: ${ms.toStringAsFixed(2)} ms');
    expect(ms, lessThan(60));
  });

  test("the map's guide goes by the roads", () {
    final world = World(context: EngineContext(extensions: [BuiltInComponents.extension])..install(TrafficKit.extension))..initialize();
    addTearDown(world.dispose);
    final traffic = TrafficSystem();
    world.addSystem(traffic);
    expect(world.guide.router, traffic);
    world.removeSystem(traffic);
    expect(world.guide.router, isNull);
  });
}
