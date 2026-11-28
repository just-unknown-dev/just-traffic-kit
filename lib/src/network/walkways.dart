import 'dart:math' as math;
import 'dart:typed_data';

import 'package:just_game_engine/just_game_engine.dart';

import '../roads/traffic_components.dart';
import 'traffic_network.dart';
import 'traffic_signals.dart';

/// What a [Walkway] is.
enum WalkwayKind {
  /// Along a road's sidewalk.
  sidewalk,

  /// Round a junction's corner, from one road's sidewalk to the next's.
  corner,

  /// Over a road on its zebra crossing.
  crossing,
}

/// Where walkways meet: a crossing's end, a sidewalk's end, the start of a
/// way round a corner.
final class WalkNode {
  WalkNode._(this.id, this.position);

  /// Its index in [TrafficNetwork.walkNodes].
  final int id;

  /// Where it is (on the sidewalk's surface).
  Vector3 position;

  /// The walkways that meet here.
  final List<Walkway> ways = [];
}

/// A way people walk: a sidewalk, a corner or a crossing, as points (on the
/// surface walked on) with the distance to each, between two [WalkNode]s.
/// Walked either way.
final class Walkway {
  Walkway._(this.id, this.kind, this._p, this.width, this.start, this.end, {this.junction, this.approach}) : _d = Float64List(_p.length ~/ 3) {
    for (var i = 1; i < _d.length; i++) {
      final dx = _p[i * 3] - _p[i * 3 - 3], dy = _p[i * 3 + 1] - _p[i * 3 - 2], dz = _p[i * 3 + 2] - _p[i * 3 - 1];
      _d[i] = _d[i - 1] + math.sqrt(dx * dx + dy * dy + dz * dz);
    }
    start.ways.add(this);
    end.ways.add(this);
  }

  /// Its index in [TrafficNetwork.walkways].
  final int id;

  /// A sidewalk, corner or crossing.
  final WalkwayKind kind;

  Float64List _p;
  final Float64List _d;

  /// How wide it is, metres: people spread across it.
  final double width;

  /// Its ends.
  final WalkNode start, end;

  /// A crossing's junction and the road (approach) it crosses.
  final TrafficJunction? junction;

  /// See [junction].
  final TrafficApproach? approach;

  /// Its length, metres.
  double get length => _d.last;

  /// The end other than [node].
  WalkNode otherEnd(WalkNode node) => identical(node, start) ? end : start;

  /// Where it is [distance] along (held at its ends), into [out].
  Vector3 positionAt(double distance, Vector3 out) {
    final d = _d, p = _p;
    final n = d.length;
    if (n < 2) return out..setValues(p[0], p[1], p[2]);
    final s = distance.clamp(0.0, d[n - 1]);
    var lo = 0, hi = n - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (d[mid] <= s) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final span = d[hi] - d[lo];
    final f = span <= 0 ? 0.0 : (s - d[lo]) / span;
    return out..setValues(p[lo * 3] + (p[hi * 3] - p[lo * 3]) * f, p[lo * 3 + 1] + (p[hi * 3 + 1] - p[lo * 3 + 1]) * f, p[lo * 3 + 2] + (p[hi * 3 + 2] - p[lo * 3 + 2]) * f);
  }

  /// Which way it runs [distance] along (unit, level), into [out].
  Vector3 tangentAt(double distance, Vector3 out) {
    final a = positionAt(distance - 0.3, Vector3.zero()), b = positionAt(distance + 0.3, Vector3.zero());
    out.setValues(b.x - a.x, 0, b.z - a.z);
    final l = out.length;
    return l > 1e-9 ? (out..scale(1 / l)) : (out..setValues(0, 0, -1));
  }

  /// The distance along it nearest [point] (level), and how far to its
  /// right the point is.
  ({double distance, double side}) nearest(Vector3 point) {
    var best = double.infinity, bestD = 0.0, bestSide = 0.0;
    for (var i = 0; i + 1 < _d.length; i++) {
      final ax = _p[i * 3], az = _p[i * 3 + 2], bx = _p[i * 3 + 3], bz = _p[i * 3 + 5];
      final ex = bx - ax, ez = bz - az;
      final l2 = ex * ex + ez * ez;
      final t = l2 <= 0 ? 0.0 : (((point.x - ax) * ex + (point.z - az) * ez) / l2).clamp(0.0, 1.0);
      final dx = point.x - (ax + ex * t), dz = point.z - (az + ez * t);
      final dist = dx * dx + dz * dz;
      if (dist < best) {
        best = dist;
        bestD = _d[i] + (_d[i + 1] - _d[i]) * t;
        final l = math.sqrt(l2);
        bestSide = l <= 0 ? 0 : (dx * ez - dz * ex) / l;
      }
    }
    return (distance: bestD, side: bestSide);
  }

  /// Whether people may start over this crossing now, needing [seconds] to
  /// get across: under lights, while the road it crosses has red for long
  /// enough; elsewhere always (they still look for a gap).
  bool walkSignal(double seconds) {
    final j = junction, a = approach;
    final signals = j?.signals;
    if (kind != WalkwayKind.crossing || j == null || a == null || signals == null) return true;
    return signals.stateOf(a.index) == SignalState.red && signals.untilGreen(a.index) > seconds + 1.5;
  }

  /// Whether it is under lights.
  bool get signalled => kind == WalkwayKind.crossing && junction?.signals != null;

  void _shift(Vector3 by) {
    final p = Float64List.fromList(_p);
    for (var i = 0; i < p.length; i += 3) {
      p[i] -= by.x;
      p[i + 1] -= by.y;
      p[i + 2] -= by.z;
    }
    _p = p;
  }

  @override
  String toString() => 'walkway#$id(${kind.name}, ${length.toStringAsFixed(1)} m)';
}

/// Builds a network's walkways: each road's sidewalks between the
/// crossings at its ends, each junction's corners and crossings.
abstract final class Walkways {
  static final Vector3 _up = Vector3(0, -1, 0);

  /// Moves [net]'s walkways back by [by].
  static void shift(TrafficNetwork net, Vector3 by) {
    for (final w in net.walkways) {
      w._shift(by);
    }
    for (final n in net.walkNodes) {
      n.position = n.position - by;
    }
  }

  /// Adds [net]'s walkways.
  static void build(TrafficNetwork net) {
    final sg = net.side == DrivingSide.right ? 1.0 : -1.0;
    WalkNode node(Vector3 at) {
      final n = WalkNode._(net.walkNodes.length, Vector3.copy(at));
      net.walkNodes.add(n);
      return n;
    }

    void way(WalkwayKind kind, List<Vector3> pts, double width, WalkNode a, WalkNode b, {TrafficJunction? junction, TrafficApproach? approach}) {
      if (pts.length < 2) return;
      final p = Float64List(pts.length * 3);
      for (var i = 0; i < pts.length; i++) {
        p
          ..[i * 3] = pts[i].x
          ..[i * 3 + 1] = pts[i].y
          ..[i * 3 + 2] = pts[i].z;
      }
      net.walkways.add(Walkway._(net.walkways.length, kind, p, width, a, b, junction: junction, approach: approach));
    }

    ({double lo, double hi}) edges(TrafficRoad road) {
      final c = road.comp;
      final f = sg * (c.median / 2 + c.laneWidth * c.lanesForward);
      final b = -sg * (c.median / 2 + c.laneWidth * c.lanesBackward);
      return (lo: math.min(f, b), hi: math.max(f, b));
    }

    // Each road's sidewalk ends: a node per side at each end.
    final ends = <(TrafficRoad, bool, bool), WalkNode>{}; // road, at end, high side
    double endAlong(TrafficRoad road, bool atEnd) {
      final j = atEnd ? road.endJunction : road.startJunction;
      var back = 0.0;
      if (j != null && !j.deadEnd && j.comp != null) {
        final a = j.approaches.firstWhere((x) => identical(x.road, road) && x.atRoadEnd == atEnd);
        back = a.hasCrosswalk ? (a.crosswalkTo - a.crosswalkFrom) / 2 : 0.5;
      }
      return atEnd ? road.end - back : road.start + back;
    }

    final p = Vector3.zero(), r = Vector3.zero();
    for (final road in net.roads) {
      final c = road.comp;
      if (c.sidewalkWidth <= 0 || road.end - road.start < 2) continue;
      final e = edges(road);
      final lift = _up * c.kerbHeight;
      final d0 = endAlong(road, false), d1 = endAlong(road, true);
      if (d1 - d0 < 1) continue;
      for (final high in [false, true]) {
        final lateral = high ? e.hi + c.sidewalkWidth / 2 : e.lo - c.sidewalkWidth / 2;
        final pts = <Vector3>[];
        final ds = <double>[d0];
        for (var i = 0; i < road.pointCount; i++) {
          final d = road.alongAt(i);
          if (d > d0 + 0.05 && d < d1 - 0.05) ds.add(d);
        }
        ds.add(d1);
        for (final d in ds) {
          road.frameAt(d, p, r);
          pts.add(p + r * lateral + lift);
        }
        final a = node(pts.first), b = node(pts.last);
        ends[(road, false, high)] = a;
        ends[(road, true, high)] = b;
        way(WalkwayKind.sidewalk, pts, c.sidewalkWidth, a, b);
      }
    }
    // Junctions: crossings over each road, corners between each two.
    for (final j in net.junctions) {
      if (j.approaches.isEmpty) continue;
      if (j.comp == null) {
        // Roads simply meeting: their sidewalks join where they end.
        if (j.deadEnd) continue;
        final here = [
          for (final a in j.approaches)
            for (final high in [false, true]) ?ends[(a.road, a.atRoadEnd, high)],
        ];
        for (var x = 0; x < here.length; x++) {
          for (var y = x + 1; y < here.length; y++) {
            if (here[x].position.distanceTo(here[y].position) < 1.5) {
              way(WalkwayKind.sidewalk, [here[x].position, here[y].position], 2, here[x], here[y]);
            }
          }
        }
        continue;
      }
      final c = j.centre;
      final sides = <(TrafficApproach, WalkNode, WalkNode, double, double)>[]; // first, second nodes, their widths
      for (final a in j.approaches) {
        final road = a.road;
        final lo = ends[(road, a.atRoadEnd, false)], hi = ends[(road, a.atRoadEnd, true)];
        if (lo == null || hi == null) continue;
        final base = math.atan2(a.direction.x, a.direction.z);
        double rel(Vector3 v) {
          var d = math.atan2(v.x - c.x, v.z - c.z) - base;
          while (d > math.pi) {
            d -= 2 * math.pi;
          }
          while (d < -math.pi) {
            d += 2 * math.pi;
          }
          return d;
        }

        final loFirst = rel(lo.position) < rel(hi.position);
        final w = road.comp.sidewalkWidth;
        sides.add((a, loFirst ? lo : hi, loFirst ? hi : lo, w, w));
        // The crossing, over the road at its zebra.
        if (a.hasCrosswalk) {
          final from = lo.position, to = hi.position;
          final e = edges(road);
          road.frameAt(a.atRoadEnd ? road.end - (a.crosswalkTo - a.crosswalkFrom) / 2 : road.start + (a.crosswalkTo - a.crosswalkFrom) / 2, p, r);
          // Down off the kerb, over, and up.
          final pts = [from, p + r * (e.lo - 0.2), p + r * (e.hi + 0.2), to];
          way(WalkwayKind.crossing, pts, a.crosswalkTo - a.crosswalkFrom, lo, hi, junction: j, approach: a);
        }
      }
      sides.sort((x, y) => math.atan2(x.$1.direction.x, x.$1.direction.z).compareTo(math.atan2(y.$1.direction.x, y.$1.direction.z)));
      if (sides.length < 2) continue;
      for (var i = 0; i < sides.length; i++) {
        final a = sides[i], b = sides[(i + 1) % sides.length];
        final gap = _gap(a.$1, b.$1);
        final from = a.$3.position, to = b.$2.position;
        List<Vector3> pts;
        if (gap > math.pi - 0.05) {
          // A straight side (a T's) or a bend's outside: along each
          // sidewalk's line to where they meet.
          final da = Vector3(a.$1.direction.x, 0, a.$1.direction.z), db = Vector3(b.$1.direction.x, 0, b.$1.direction.z);
          final meet = gap > math.pi + 0.05 ? _meet(from, da, to, db) : null;
          pts = meet == null ? [from, to] : [from, meet..y = from.y, to];
        } else {
          pts = _corner(j, a.$1, b.$1, from, to, sg);
        }
        way(WalkwayKind.corner, pts, math.min(a.$4, b.$4), a.$3, b.$2);
      }
    }
  }

  /// The angle round the junction from [a]'s road to [b]'s (0..2π).
  static double _gap(TrafficApproach a, TrafficApproach b) {
    var g = math.atan2(b.direction.x, b.direction.z) - math.atan2(a.direction.x, a.direction.z);
    while (g <= 0) {
      g += 2 * math.pi;
    }
    while (g > 2 * math.pi) {
      g -= 2 * math.pi;
    }
    return g;
  }

  /// Where the level lines p + t·d and q + s·e meet, or null.
  static Vector3? _meet(Vector3 p, Vector3 d, Vector3 q, Vector3 e) {
    final den = d.x * e.z - d.z * e.x;
    if (den.abs() < 1e-6) return null;
    final t = ((q.x - p.x) * e.z - (q.z - p.z) * e.x) / den;
    return Vector3(p.x + d.x * t, p.y, p.z + d.z * t);
  }

  /// The way round [j]'s corner from approach [a]'s sidewalk (at [from]) to
  /// [b]'s (at [to]): along each sidewalk's middle and round the kerb's
  /// curve between them.
  static List<Vector3> _corner(TrafficJunction j, TrafficApproach a, TrafficApproach b, Vector3 from, Vector3 to, double sg) {
    final da = Vector3(a.direction.x, 0, a.direction.z), db = Vector3(b.direction.x, 0, b.direction.z);
    final radius = j.comp?.cornerRadius ?? 4;
    // Lines along each sidewalk's middle, through the nodes.
    // The kerb's curve is centred [radius] in from the kerbs; the sidewalks'
    // middles are half a sidewalk in, so the walk round it is that much
    // tighter.
    final centre = _meetOffset(from, da, to, db, j.centre, math.max(0.5, radius - a.road.comp.sidewalkWidth / 2));
    if (centre == null) return [from, to];
    Vector3 foot(Vector3 origin, Vector3 dir) {
      final t = (centre - origin).dot(dir);
      return origin + dir * t;
    }

    final ta = foot(from, da)..y = from.y;
    final tb = foot(to, db)..y = to.y;
    // The tangent points must lie between the nodes and the junction.
    if ((ta - j.centre).dot(da) > (from - j.centre).dot(da) || (tb - j.centre).dot(db) > (to - j.centre).dot(db)) return [from, to];
    final rad = Vector3(ta.x - centre.x, 0, ta.z - centre.z).length;
    final a0 = math.atan2(ta.x - centre.x, ta.z - centre.z);
    var sweep = math.atan2(tb.x - centre.x, tb.z - centre.z) - a0;
    while (sweep > math.pi) {
      sweep -= 2 * math.pi;
    }
    while (sweep < -math.pi) {
      sweep += 2 * math.pi;
    }
    final pts = <Vector3>[from];
    const steps = 6;
    for (var i = 0; i <= steps; i++) {
      final t = a0 + sweep * i / steps;
      pts.add(Vector3(centre.x + math.sin(t) * rad, from.y + (to.y - from.y) * i / steps, centre.z + math.cos(t) * rad));
    }
    pts.add(to);
    return pts;
  }

  /// The centre of the curve [radius] from both sidewalk lines (each
  /// through a node along its road), on the corner's side away from [mid].
  static Vector3? _meetOffset(Vector3 p, Vector3 d, Vector3 q, Vector3 e, Vector3 mid, double radius) {
    // Offset each line away from the junction's middle, towards the corner.
    Vector3 away(Vector3 point, Vector3 dir) {
      final n = Vector3(dir.z, 0, -dir.x);
      final side = (point - mid).dot(n);
      return side >= 0 ? n : -n;
    }

    final op = p + away(p, d) * radius, oq = q + away(q, e) * radius;
    final den = d.x * e.z - d.z * e.x;
    if (den.abs() < 1e-6) return null;
    final t = ((oq.x - op.x) * e.z - (oq.z - op.z) * e.x) / den;
    // The corner's centre lies beyond the sidewalks, in the block.
    final c = Vector3(op.x + d.x * t, p.y, op.z + d.z * t);
    return c;
  }
}
