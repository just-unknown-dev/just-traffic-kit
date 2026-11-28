// Drawing a road through a city: where it joins, splits and crosses the
// roads already there, and where it makes junctions (what the editor's Road
// tool does with the entities).

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

import 'network_test.dart' show road;

Vector3 v(double x, double z) => Vector3(x, 0, z);

/// Whether [a] and [b] are the same place, level, within [tol].
Matcher near(Vector3 b, {double tol = 0.05}) => predicate<Vector3>((a) => (a.x - b.x).abs() < tol && (a.z - b.z).abs() < tol, 'near $b');

RoadDrawPlan draw(List<Vector3> points, List<TrafficRoadInput> roads, {List<Vector3> junctions = const [], bool curved = false}) =>
    RoadDrawing.plan(points: points, curved: curved, roads: roads, curvedRoads: [for (final _ in roads) false], junctions: junctions);

void main() {
  test('a road on its own: one piece, no junctions', () {
    final plan = draw([v(0, 0), v(50, 0), v(50, 40)], const []);
    expect(plan.road, hasLength(1));
    expect(plan.road.single.points, [near(v(0, 0)), near(v(50, 0)), near(v(50, 40))]);
    expect(plan.splits, isEmpty);
    expect(plan.junctions, isEmpty);
  });

  test("an end on another road's middle: a T, that road split there", () {
    final plan = draw([v(40, 50), v(40, 0)], [road(v(0, 0), v(100, 0))]);
    expect(plan.junctions, [near(v(40, 0))]);
    expect(plan.road, hasLength(1));
    final split = plan.splits.single;
    expect(split.road, 0);
    expect(split.pieces, hasLength(2));
    expect(split.pieces[0].points, [near(v(0, 0)), near(v(40, 0))]);
    expect(split.pieces[1].points, [near(v(40, 0)), near(v(100, 0))]);
    expect([split.pieces[0].keepsStart, split.pieces[0].keepsEnd], [true, false]);
    expect([split.pieces[1].keepsStart, split.pieces[1].keepsEnd], [false, true]);
  });

  test('a road across another: both split where they cross, a junction there', () {
    final plan = draw([v(30, -50), v(30, 50)], [road(v(0, 0), v(100, 0))]);
    expect(plan.junctions, [near(v(30, 0))]);
    expect(plan.road, hasLength(2));
    expect(plan.road[0].points.last, near(v(30, 0)));
    expect(plan.road[1].points.first, near(v(30, 0)));
    expect(plan.splits.single.pieces, hasLength(2));
  });

  test('across two roads: two junctions, three pieces', () {
    final plan = draw([v(30, -50), v(30, 150)], [road(v(0, 0), v(100, 0)), road(v(0, 100), v(100, 100))]);
    expect(plan.junctions, [near(v(30, 0)), near(v(30, 100))]);
    expect(plan.road, hasLength(3));
    expect(plan.splits.map((s) => s.road), [0, 1]);
  });

  test('end to end with one road: it carries on, no junction; a third end makes one', () {
    final one = draw([v(100, 0), v(150, 30)], [road(v(0, 0), v(100, 0))]);
    expect(one.junctions, isEmpty);
    expect(one.splits, isEmpty);
    final three = draw([v(100, 0), v(100, 60)], [road(v(0, 0), v(100, 0)), road(v(100, 0), v(200, 0))]);
    expect(three.junctions, [near(v(100, 0))]);
    expect(three.splits, isEmpty);
  });

  test('ends at a junction join it; a road through one is cut at it', () {
    final roads = [road(v(10, 0), v(100, 0)), road(v(-100, 0), v(-10, 0))];
    final at = draw([v(0, 0), v(0, 80)], roads, junctions: [v(0, 0)]);
    expect(at.junctions, isEmpty);
    expect(at.road, hasLength(1));
    // Straight through the junction's middle: two pieces meeting there.
    final through = draw([v(0, -80), v(0, 80)], [road(v(-100, 0), v(100, 0))], junctions: [v(0, 2)]);
    expect(through.junctions, isEmpty, reason: 'the one there');
    expect(through.road, hasLength(2));
    expect(through.road[0].points.last, near(v(0, 2), tol: 0.5));
  });

  test('a curved road keeps its shape in its pieces', () {
    final plan = RoadDrawing.plan(
      points: [v(0, -60), v(20, 0), v(0, 60)],
      curved: true,
      roads: [road(v(-50, 0), v(80, 0))],
      curvedRoads: const [false],
      junctions: const [],
    );
    expect(plan.junctions, hasLength(1));
    expect(plan.road, hasLength(2));
    expect(plan.road.every((p) => p.curved), isTrue);
    expect(plan.road.every((p) => p.points.length > 3), isTrue, reason: 'points along the curve');
    // The crossing is on the curve, where it meets the straight road.
    expect(plan.junctions.single.z, closeTo(0, 0.05));
    expect(plan.junctions.single.x, greaterThan(15));
  });

  test('snapping: a junction first, then a road end, then a point on a road', () {
    final roads = [road(v(0, 0), v(100, 0))];
    expect(RoadDrawing.snap(v(1, 2), roads: roads, junctions: [v(0, 0)])?.kind, RoadSnapKind.junction);
    expect(RoadDrawing.snap(v(98, 3), roads: roads, junctions: const [])?.kind, RoadSnapKind.end);
    final on = RoadDrawing.snap(v(50, 2), roads: roads, junctions: const [])!;
    expect(on.kind, RoadSnapKind.onRoad);
    expect(on.at, near(v(50, 0)));
    expect(RoadDrawing.snap(v(50, 30), roads: roads, junctions: const []), isNull);
  });
}
