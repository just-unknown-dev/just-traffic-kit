import 'dart:math' as math;
import 'dart:typed_data';

import 'package:just_game_engine/just_game_engine.dart';

import 'traffic_agent.dart';
import 'traffic_network.dart';

/// What a [TrafficPath] is.
enum TrafficPathKind {
  /// A lane along a road.
  lane,

  /// A turn (or straight on) through a junction, from a lane to a lane.
  connection,
}

/// Which way a connection turns.
enum TurnKind {
  /// Straight on.
  straight,

  /// The turn that stays on the driving side (right when keeping right):
  /// short, crossing no oncoming lane.
  near,

  /// The turn across the oncoming lanes (left when keeping right).
  far,

  /// Back the way it came.
  uTurn,
}

/// Where a connection crosses, or comes too close to, another in the same
/// junction: [at] metres along its own path and [otherAt] along [other]'s.
final class TrafficConflict {
  /// A conflict with [other].
  TrafficConflict(this.other, this.at, this.otherAt, {required this.yields, required this.merge});

  /// The other connection.
  final TrafficPath other;

  /// Where along each the two meet, metres.
  final double at, otherAt;

  /// Whether a car on this connection gives way to one on [other] (when
  /// both may go: under lights, only within a phase).
  final bool yields;

  /// Whether they end in the same lane (merging) rather than crossing.
  final bool merge;
}

/// A path cars drive: a lane along a road or a connection through a
/// junction, as points along it (in the world's coordinates) with the
/// distance to each, what follows it, and who is on it now.
final class TrafficPath {
  /// A path through [points] (x, y, z each).
  TrafficPath({
    required this.id,
    required this.kind,
    required Float64List points,
    required this.speedLimit,
    required this.width,
    this.road,
    this.forward = true,
    this.laneIndex = 0,
    this.junction,
    this.turn = TurnKind.straight,
  }) : _p = points,
       _d = Float64List(points.length ~/ 3) {
    for (var i = 1; i < _d.length; i++) {
      final dx = _p[i * 3] - _p[i * 3 - 3];
      final dy = _p[i * 3 + 1] - _p[i * 3 - 2];
      final dz = _p[i * 3 + 2] - _p[i * 3 - 1];
      _d[i] = _d[i - 1] + math.sqrt(dx * dx + dy * dy + dz * dz);
    }
    _curveSpeed = _curveSpeeds();
  }

  /// Its index in [TrafficNetwork.paths].
  final int id;

  /// A lane or a connection.
  final TrafficPathKind kind;

  Float64List _p;
  final Float64List _d;
  late Float64List _curveSpeed;

  /// The road a lane runs along.
  final TrafficRoad? road;

  /// Whether a lane runs the way its road's spline does.
  final bool forward;

  /// A lane's place counted out from the middle of the road: 0 innermost.
  final int laneIndex;

  /// The junction a connection runs through.
  final TrafficJunction? junction;

  /// Which way a connection turns.
  final TurnKind turn;

  /// Its speed limit, m/s.
  final double speedLimit;

  /// Its width, metres.
  final double width;

  /// What a car may drive on to at its end.
  final List<TrafficPath> next = [];

  /// What leads on to it.
  final List<TrafficPath> previous = [];

  /// A lane's neighbours the same way: one lane further out (towards the
  /// kerb) and one further in (towards the middle), when there are.
  TrafficPath? outer, inner;

  /// A lane's nearest lane the other way (its innermost): where a car goes
  /// round something stopped.
  TrafficPath? oncoming;

  /// For a lane into a junction: that junction's approach.
  TrafficApproach? endApproach;

  /// For a lane out of a junction: that junction's approach.
  TrafficApproach? startApproach;

  /// For a lane into a junction: how far along cars stop for it (before its
  /// crossing); its length otherwise.
  double stopLine = double.infinity;

  /// A connection's lanes in and out.
  TrafficPath? from, to;

  /// Where a connection crosses or merges with others in its junction.
  final List<TrafficConflict> conflicts = [];

  /// Who is on it now, by how far along, nearest the start first: kept by
  /// the traffic system each step.
  final List<TrafficAgent> agents = [];

  /// Its length, metres.
  double get length => _d.last;

  /// How many points it has.
  int get pointCount => _d.length;

  /// How far along point [i] is.
  double distanceAt(int i) => _d[i];

  /// Point [i] into [out].
  Vector3 pointInto(int i, Vector3 out) => out..setValues(_p[i * 3], _p[i * 3 + 1], _p[i * 3 + 2]);

  /// The points, x, y, z each: read only.
  Float64List get points => _p;

  /// The segment [distance] lies in, and how far through it.
  (int, double) _locate(double distance) {
    final d = _d;
    if (distance <= 0) return (0, 0);
    final n = d.length;
    if (distance >= d[n - 1]) return (n - 2, 1);
    var lo = 0, hi = n - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (d[mid] <= distance) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final span = d[hi] - d[lo];
    return (lo, span <= 0 ? 0 : (distance - d[lo]) / span);
  }

  /// Where it is [distance] along (held at its ends), into [out].
  Vector3 positionAt(double distance, Vector3 out) {
    if (_d.length < 2) return out..setValues(_p[0], _p[1], _p[2]);
    final (i, f) = _locate(distance);
    final a = i * 3, b = a + 3;
    final p = _p;
    // Past an end, carried on along its first or last segment.
    var t = f;
    if (distance < 0) {
      final span = _d[1] - _d[0];
      t = span <= 0 ? 0 : distance / span;
    } else if (distance > length) {
      final span = _d[i + 1] - _d[i];
      t = span <= 0 ? 1 : 1 + (distance - length) / span;
    }
    return out..setValues(p[a] + (p[b] - p[a]) * t, p[a + 1] + (p[b + 1] - p[a + 1]) * t, p[a + 2] + (p[b + 2] - p[a + 2]) * t);
  }

  /// Which way it runs [distance] along (unit length), into [out].
  Vector3 tangentAt(double distance, Vector3 out) {
    if (_d.length < 2) return out..setValues(0, 0, -1);
    final (i, _) = _locate(distance.clamp(0, length));
    final a = i * 3, b = a + 3;
    out.setValues(_p[b] - _p[a], _p[b + 1] - _p[a + 1], _p[b + 2] - _p[a + 2]);
    final l = out.length;
    if (l > 0) out.scale(1 / l);
    return out;
  }

  /// The fastest a car takes it [distance] along for its bend: 2.6 m/s²
  /// sideways at most, and never above [speedLimit].
  double curveSpeedAt(double distance) {
    final (i, _) = _locate(distance.clamp(0, length));
    return _curveSpeed[i];
  }

  /// The slowest it may be taken from [from] to [to] along it.
  double slowestBetween(double from, double to) {
    if (to < from) return speedLimit;
    final (i0, _) = _locate(from.clamp(0, length));
    final (i1, _) = _locate(to.clamp(0, length));
    var v = speedLimit;
    for (var i = i0; i <= i1; i++) {
      v = math.min(v, _curveSpeed[i]);
    }
    return v;
  }

  Float64List _curveSpeeds() {
    final n = _d.length;
    final out = Float64List(math.max(1, n - 1))..fillRange(0, math.max(1, n - 1), speedLimit);
    if (n < 3) return out;
    // A segment's bend: the turn to the next over the distance it takes.
    double heading(int i) => math.atan2(_p[i * 3 + 3] - _p[i * 3], _p[i * 3 + 5] - _p[i * 3 + 2]);
    for (var i = 0; i < n - 2; i++) {
      var turn = (heading(i + 1) - heading(i)).abs();
      if (turn > math.pi) turn = 2 * math.pi - turn;
      final span = (_d[i + 2] - _d[i]) / 2;
      if (turn < 1e-4 || span <= 0) continue;
      final radius = span / turn;
      final v = math.min(speedLimit, math.sqrt(2.6 * radius));
      out[i] = math.min(out[i], v);
      out[i + 1] = math.min(out[i + 1], v);
    }
    return out;
  }

  /// The distance along it nearest [point] (in the ground's plane, x and
  /// z), searching [from]..[to] when given; and how far to the side the
  /// point is (positive to the right of the way it runs).
  ({double distance, double side}) nearest(Vector3 point, {double from = 0, double to = double.infinity}) {
    var best = double.infinity, bestD = 0.0, bestSide = 0.0;
    final n = _d.length;
    var i0 = 0, i1 = n - 2;
    if (from > 0) i0 = _locate(from).$1;
    if (to < length) i1 = _locate(to).$1;
    for (var i = i0; i <= i1 && i < n - 1; i++) {
      final ax = _p[i * 3], az = _p[i * 3 + 2];
      final bx = _p[i * 3 + 3], bz = _p[i * 3 + 5];
      final ex = bx - ax, ez = bz - az;
      final l2 = ex * ex + ez * ez;
      final t = l2 <= 0 ? 0.0 : (((point.x - ax) * ex + (point.z - az) * ez) / l2).clamp(0.0, 1.0);
      final px = ax + ex * t, pz = az + ez * t;
      final dx = point.x - px, dz = point.z - pz;
      final dist = dx * dx + dz * dz;
      if (dist < best) {
        best = dist;
        bestD = _d[i] + (_d[i + 1] - _d[i]) * t;
        // Right of the way it runs is forward × up; up is -Y: (-ez, 0, ex)
        // per unit, so a point's side is its offset dotted with that.
        final l = math.sqrt(l2);
        bestSide = l <= 0 ? 0 : (dx * -ez + dz * ex) / l * -1;
      }
    }
    return (distance: bestD, side: bestSide);
  }

  /// For a lane: how far along its road's centre line each of its points
  /// is (rising for a forward lane, falling for a backward one).
  Float64List? roadAlong;

  /// For a lane: how far along its road's centre line [distance] along it
  /// is.
  double roadDistanceAt(double distance) {
    final r = roadAlong;
    if (r == null || _d.length < 2) return distance;
    final (i, f) = _locate(distance);
    return r[i] + (r[i + 1] - r[i]) * f;
  }

  /// For a lane: how far along it the point [roadDistance] along its road's
  /// centre line is (held at its ends).
  double distanceAtRoad(double roadDistance) {
    final r = roadAlong;
    if (r == null || _d.length < 2) return roadDistance;
    final n = r.length;
    final rising = r[n - 1] >= r[0];
    // Binary search on a monotone list.
    var lo = 0, hi = n - 1;
    bool before(int i) => rising ? r[i] <= roadDistance : r[i] >= roadDistance;
    if (!before(0)) return 0;
    if (before(n - 1)) return length;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (before(mid)) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final span = r[hi] - r[lo];
    final f = span == 0 ? 0.0 : (roadDistance - r[lo]) / span;
    return _d[lo] + (_d[hi] - _d[lo]) * f;
  }

  /// [distance] along this lane as the same place on [other], a lane of the
  /// same road (either way).
  double mapTo(TrafficPath other, double distance) => other.distanceAtRoad(roadDistanceAt(distance));

  /// Moves it back by [by] (the world's origin shifted).
  void shift(Vector3 by) {
    final p = Float64List.fromList(_p);
    for (var i = 0; i < p.length; i += 3) {
      p[i] -= by.x;
      p[i + 1] -= by.y;
      p[i + 2] -= by.z;
    }
    _p = p;
  }

  /// Puts [agent] in its list, by how far along it is.
  void sortAgents() {
    final a = agents;
    // Insertion sort: nearly sorted from one step to the next.
    for (var i = 1; i < a.length; i++) {
      final x = a[i];
      var j = i - 1;
      while (j >= 0 && a[j].s > x.s) {
        a[j + 1] = a[j];
        j--;
      }
      a[j + 1] = x;
    }
  }

  @override
  String toString() => kind == TrafficPathKind.lane
      ? 'lane#$id(${forward ? 'fwd' : 'back'} $laneIndex, ${length.toStringAsFixed(1)} m)'
      : 'turn#$id(${turn.name}, ${length.toStringAsFixed(1)} m)';
}
