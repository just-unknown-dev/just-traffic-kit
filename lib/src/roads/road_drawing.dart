import 'dart:math' as math;

import 'package:just_game_engine/just_game_engine.dart';

import '../network/traffic_network.dart' show TrafficRoadInput;

/// A piece of road to make: its centre line's control points (in the
/// world), curved through them or straight between, and whether its ends
/// are the ends of the road it was cut from (so that road's settings for
/// that end go with it).
final class RoadPiece {
  /// A piece through [points].
  RoadPiece(this.points, {required this.curved, this.keepsStart = true, this.keepsEnd = true});

  /// Its control points, first to last, in the world.
  final List<Vector3> points;

  /// Curved through its points (else straight between them).
  final bool curved;

  /// Whether its start, and its end, are the start and end of the road it
  /// was cut from.
  final bool keepsStart, keepsEnd;
}

/// A road the new one cuts: [road] (an index into the roads planned
/// against) made [pieces] instead.
final class RoadSplit {
  /// [road] split into [pieces].
  RoadSplit(this.road, this.pieces);

  /// Which road ([RoadDrawing.plan]'s `roads`).
  final int road;

  /// What it becomes, in order along it.
  final List<RoadPiece> pieces;
}

/// What drawing a road does to a city: the road (in pieces where it meets
/// others), the roads it cuts, and the junctions it makes.
final class RoadDrawPlan {
  RoadDrawPlan._(this.road, this.splits, this.junctions);

  /// The new road, in pieces between the junctions it makes or passes.
  final List<RoadPiece> road;

  /// The roads it cuts in two (or more).
  final List<RoadSplit> splits;

  /// Where it makes junctions.
  final List<Vector3> junctions;
}

/// Where a point drawn near the roads lands: on a [junction]'s middle, a
/// road's [end], or on a road's centre line ([onRoad]).
enum RoadSnapKind {
  /// A junction's middle.
  junction,

  /// A road's end.
  end,

  /// A point on a road's centre line.
  onRoad,
}

/// Lays a road drawn through a city out among its roads and junctions: ends
/// join the junctions and road ends they are drawn to, an end on a road
/// splits it with a junction (a T), and a crossing splits both roads with a
/// junction. Pure: the editor's Road tool makes and removes the entities.
abstract final class RoadDrawing {
  /// How near a drawn point snaps to a junction or a road's end, metres.
  static const double snapReach = 5;

  /// How near a crossing or an end comes to a junction and still counts as
  /// at it, metres.
  static const double junctionReach = 9;

  /// How near its ends a road is never cut, metres.
  static const double endKeep = 3;

  /// Where [point] snaps among [roads] and [junctions], within [reach]: a
  /// junction's middle first, then a road's end, then the nearest point on a
  /// road's centre line (within half its asphalt). Null when nothing is
  /// near.
  static ({Vector3 at, RoadSnapKind kind})? snap(
    Vector3 point, {
    required List<TrafficRoadInput> roads,
    required List<Vector3> junctions,
    double reach = snapReach,
  }) {
    for (final j in junctions) {
      if (_level(j, point) < reach) return (at: Vector3.copy(j), kind: RoadSnapKind.junction);
    }
    ({Vector3 at, RoadSnapKind kind})? best;
    var nearest = reach;
    for (final r in roads) {
      if (r.closed || r.positions.length < 2) continue;
      for (final e in [r.positions.first, r.positions.last]) {
        final d = _level(e, point);
        if (d < nearest) {
          nearest = d;
          best = (at: Vector3.copy(e), kind: RoadSnapKind.end);
        }
      }
    }
    if (best != null) return best;
    for (final r in roads) {
      if (r.positions.length < 2) continue;
      final line = _Line(r.positions);
      final n = line.nearest(point);
      if (n.dist < r.road.halfAsphalt + 0.5 && n.s > endKeep && n.s < line.length - endKeep) {
        return (at: line.at(n.s), kind: RoadSnapKind.onRoad);
      }
    }
    return null;
  }

  /// Lays out a road through [points] (in the world, [curved] through them
  /// or straight between) among [roads] (each curved or not: [curvedRoads])
  /// and the junctions at [junctions].
  static RoadDrawPlan plan({
    required List<Vector3> points,
    required bool curved,
    required List<TrafficRoadInput> roads,
    required List<bool> curvedRoads,
    required List<Vector3> junctions,
  }) {
    final drawn = _Line(curved ? _catmullRom(points) : points);
    final cuts = <double>[];
    final roadCuts = <int, List<double>>{};
    final made = <Vector3>[];
    Vector3? junctionNear(Vector3 p) {
      for (final j in [...junctions, ...made]) {
        if (_level(j, p) < junctionReach) return j;
      }
      return null;
    }

    final lines = [for (final r in roads) r.closed || r.positions.length < 2 ? null : _Line(r.positions)];

    // Its ends: at a junction, at road ends, or on a road.
    for (final atEnd in [false, true]) {
      final p = atEnd ? drawn.p.last : drawn.p.first;
      if (junctionNear(p) != null) continue;
      var ends = 0;
      for (final line in lines) {
        if (line == null) continue;
        if (_level(line.p.first, p) < snapReach) ends++;
        if (_level(line.p.last, p) < snapReach) ends++;
      }
      if (ends >= 2) {
        // A third road's end where two meet: a junction.
        made.add(Vector3.copy(p));
        continue;
      }
      if (ends == 1) continue; // two roads end to end: one carries on into the other
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line == null) continue;
        final n = line.nearest(p);
        if (n.dist < roads[i].road.halfAsphalt + 1 && n.s > endKeep && n.s < line.length - endKeep) {
          (roadCuts[i] ??= []).add(n.s);
          made.add(line.at(n.s));
          break;
        }
      }
    }

    // Where it crosses roads.
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line == null) continue;
      for (final (sd, sq, at) in _crossings(drawn, line)) {
        if (sd < endKeep || sd > drawn.length - endKeep) continue;
        if (sq < endKeep || sq > line.length - endKeep) continue;
        final near = junctionNear(at);
        if (near != null) {
          if (junctions.any((j) => identical(j, near))) {
            // Through a junction that is there: the new road meets it.
            cuts.add(drawn.nearest(near).s);
          } else {
            // Another road crossing where this one has a junction already.
            cuts.add(sd);
            (roadCuts[i] ??= []).add(sq);
          }
          continue;
        }
        cuts.add(sd);
        (roadCuts[i] ??= []).add(sq);
        made.add(at);
      }
    }

    final road = _pieces(drawn, cuts, curved: curved);
    final splits = [
      for (final MapEntry(key: i, value: at) in roadCuts.entries)
        if (_pieces(lines[i]!, at, curved: curvedRoads[i]) case final pieces when pieces.length > 1) RoadSplit(i, pieces),
    ]..sort((a, b) => a.road.compareTo(b.road));
    return RoadDrawPlan._(road, splits, made);
  }

  /// [line] cut at [at] (metres along it; within 2 m of one another, one
  /// cut), as pieces: straight ones keep its corners, curved ones points
  /// every 6 m.
  static List<RoadPiece> _pieces(_Line line, List<double> at, {required bool curved}) {
    final cuts = [...at.where((s) => s > 1 && s < line.length - 1)]..sort();
    final kept = <double>[];
    for (final s in cuts) {
      if (kept.isEmpty || s - kept.last > 2) kept.add(s);
    }
    final bounds = [0.0, ...kept, line.length];
    return [
      for (var k = 0; k + 1 < bounds.length; k++)
        RoadPiece(
          curved ? line.resample(bounds[k], bounds[k + 1], 6) : _simplify(line.slice(bounds[k], bounds[k + 1])),
          curved: curved,
          keepsStart: k == 0,
          keepsEnd: k + 2 == bounds.length,
        ),
    ];
  }

  /// Where [a] and [b] cross, level: metres along each, and the point.
  static List<(double, double, Vector3)> _crossings(_Line a, _Line b) {
    final out = <(double, double, Vector3)>[];
    for (var i = 0; i + 1 < a.p.length; i++) {
      final p0 = a.p[i], p1 = a.p[i + 1];
      for (var k = 0; k + 1 < b.p.length; k++) {
        final q0 = b.p[k], q1 = b.p[k + 1];
        final rx = p1.x - p0.x, rz = p1.z - p0.z, sx = q1.x - q0.x, sz = q1.z - q0.z;
        final den = rx * sz - rz * sx;
        if (den.abs() < 1e-9) continue;
        final qx = q0.x - p0.x, qz = q0.z - p0.z;
        final t = (qx * sz - qz * sx) / den, u = (qx * rz - qz * rx) / den;
        if (t < 0 || t > 1 || u < 0 || u > 1) continue;
        final at = p0 + (p1 - p0) * t;
        at.y = (at.y + (q0.y + (q1.y - q0.y) * u)) / 2;
        out.add((a.d[i] + (a.d[i + 1] - a.d[i]) * t, b.d[k] + (b.d[k + 1] - b.d[k]) * u, at));
      }
    }
    return out;
  }

  /// [points] without those on a straight line between their neighbours.
  static List<Vector3> _simplify(List<Vector3> points) {
    if (points.length < 3) return points;
    final out = [points.first];
    for (var i = 1; i + 1 < points.length; i++) {
      final a = out.last, b = points[i], c = points[i + 1];
      final ab = b - a, bc = c - b;
      if (ab.length < 1e-6) continue;
      final cross = ab.cross(bc).length / math.max(1e-9, ab.length * bc.length);
      if (cross > 1e-3) out.add(b);
    }
    out.add(points.last);
    return out;
  }

  /// A curve through [points], sampled (Catmull-Rom, as a curved spline
  /// runs).
  static List<Vector3> _catmullRom(List<Vector3> points) {
    if (points.length < 3) return points;
    final out = <Vector3>[];
    for (var i = 0; i + 1 < points.length; i++) {
      final p0 = points[math.max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[math.min(points.length - 1, i + 2)];
      for (var k = 0; k < 12; k++) {
        final t = k / 12, t2 = t * t, t3 = t2 * t;
        out.add(
          (p1 * 2 + (p2 - p0) * t + (p0 * 2 - p1 * 5 + p2 * 4 - p3) * t2 + (-p0 + p1 * 3 - p2 * 3 + p3) * t3)..scale(0.5),
        );
      }
    }
    out.add(Vector3.copy(points.last));
    return out;
  }

  static double _level(Vector3 a, Vector3 b) {
    final dx = a.x - b.x, dz = a.z - b.z;
    return math.sqrt(dx * dx + dz * dz);
  }
}

/// A polyline with its points' distances along it.
final class _Line {
  _Line(List<Vector3> points) : p = points, d = List<double>.filled(points.length, 0) {
    for (var i = 1; i < p.length; i++) {
      d[i] = d[i - 1] + p[i].distanceTo(p[i - 1]);
    }
  }

  final List<Vector3> p;
  final List<double> d;

  double get length => d.last;

  /// The point [s] metres along.
  Vector3 at(double s) {
    if (s <= 0) return Vector3.copy(p.first);
    if (s >= length) return Vector3.copy(p.last);
    var i = 0;
    while (i + 2 < d.length && d[i + 1] < s) {
      i++;
    }
    final span = d[i + 1] - d[i];
    final f = span <= 0 ? 0.0 : (s - d[i]) / span;
    return p[i] + (p[i + 1] - p[i]) * f;
  }

  /// Its points from [s0] to [s1], those ends included.
  List<Vector3> slice(double s0, double s1) => [
    at(s0),
    for (var i = 0; i < p.length; i++)
      if (d[i] > s0 + 1e-6 && d[i] < s1 - 1e-6) Vector3.copy(p[i]),
    at(s1),
  ];

  /// Points from [s0] to [s1] about every [step] metres, ends included.
  List<Vector3> resample(double s0, double s1, double step) {
    final n = math.max(1, ((s1 - s0) / step).round());
    return [for (var k = 0; k <= n; k++) at(s0 + (s1 - s0) * k / n)];
  }

  /// The point on it nearest [q], level: metres along, and how far off.
  ({double s, double dist}) nearest(Vector3 q) {
    var best = double.infinity, bestS = 0.0;
    for (var i = 0; i + 1 < p.length; i++) {
      final a = p[i], b = p[i + 1];
      final ex = b.x - a.x, ez = b.z - a.z;
      final l2 = ex * ex + ez * ez;
      final t = l2 <= 0 ? 0.0 : (((q.x - a.x) * ex + (q.z - a.z) * ez) / l2).clamp(0.0, 1.0);
      final px = a.x + ex * t - q.x, pz = a.z + ez * t - q.z;
      final dist = math.sqrt(px * px + pz * pz);
      if (dist < best) {
        best = dist;
        bestS = d[i] + (d[i + 1] - d[i]) * t;
      }
    }
    return (s: bestS, dist: best);
  }
}
