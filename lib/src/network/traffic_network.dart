import 'dart:math' as math;
import 'dart:typed_data';

import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

import '../roads/traffic_components.dart';
import 'traffic_agent.dart';
import 'traffic_path.dart';
import 'traffic_signals.dart';
import 'walkways.dart';

/// A road for [TrafficNetwork.build]: its centre line in the world's
/// coordinates, sampled, with the way to its right at each sample.
final class TrafficRoadInput {
  /// A road through [positions].
  TrafficRoadInput({this.entity, required this.road, required this.positions, required this.rights, this.closed = false});

  /// Its entity, when it has one.
  final Entity? entity;

  /// What kind of road.
  final Road3DComponent road;

  /// Its centre line, and the way to its right (unit length) at each point.
  final List<Vector3> positions, rights;

  /// Whether it runs on round from its last point to its first.
  final bool closed;
}

/// A junction for [TrafficNetwork.build].
final class TrafficJunctionInput {
  /// A junction at [centre].
  TrafficJunctionInput({this.entity, required this.junction, required this.centre});

  /// Its entity, when it has one.
  final Entity? entity;

  /// How it is controlled.
  final Junction3DComponent junction;

  /// Its middle.
  final Vector3 centre;
}

/// A road in a [TrafficNetwork]: its centre line, its lanes, and the
/// junctions at its ends.
final class TrafficRoad {
  TrafficRoad._(this.index, this.entity, this.comp, this._centre, this._rights, this._along, this.closed);

  /// Its index in [TrafficNetwork.roads].
  final int index;

  /// Its entity.
  final Entity? entity;

  /// What kind of road.
  final Road3DComponent comp;

  Float64List _centre;
  final Float64List _rights;
  final Float64List _along;

  /// Whether it is a loop.
  final bool closed;

  /// How far along its centre line its lanes start and end (past the
  /// junction boxes at its ends).
  double start = 0, end = 0;

  /// The junctions (or dead ends) at its start and end.
  TrafficJunction? startJunction, endJunction;

  /// Its lanes the way the spline runs, and the other way, innermost first.
  final List<TrafficPath> forwardLanes = [], backwardLanes = [];

  /// Its centre line's length.
  double get length => _along.last;

  /// How many points its centre line has.
  int get pointCount => _along.length;

  /// How far along point [i] is.
  double alongAt(int i) => _along[i];

  /// Where its centre line is [distance] along, and its right there.
  void frameAt(double distance, Vector3 position, Vector3 right) {
    final n = _along.length;
    if (n < 2) {
      position.setValues(_centre[0], _centre[1], _centre[2]);
      right.setValues(_rights[0], _rights[1], _rights[2]);
      return;
    }
    var lo = 0, hi = n - 1;
    final d = distance.clamp(0.0, length);
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (_along[mid] <= d) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final span = _along[hi] - _along[lo];
    final f = span <= 0 ? 0.0 : (d - _along[lo]) / span;
    double mix(Float64List v, int k) => v[lo * 3 + k] + (v[hi * 3 + k] - v[lo * 3 + k]) * f;
    position.setValues(mix(_centre, 0), mix(_centre, 1), mix(_centre, 2));
    right.setValues(mix(_rights, 0), mix(_rights, 1), mix(_rights, 2));
    final l = right.length;
    if (l > 0) right.scale(1 / l);
  }

  /// Its asphalt's width from the centre line on the driving side and on
  /// the other side, under [side].
  ({double driving, double other}) widths(DrivingSide side) {
    final r = comp;
    return (driving: r.median / 2 + r.laneWidth * r.lanesForward, other: r.median / 2 + r.laneWidth * r.lanesBackward);
  }

  void _shift(Vector3 by) {
    final c = Float64List.fromList(_centre);
    for (var i = 0; i < c.length; i += 3) {
      c[i] -= by.x;
      c[i + 1] -= by.y;
      c[i + 2] -= by.z;
    }
    _centre = c;
  }
}

/// One road's end at a junction: its lanes in and out, and which way it
/// leaves.
final class TrafficApproach {
  TrafficApproach._(this.junction, this.road, this.atRoadEnd, this.direction);

  /// The junction.
  final TrafficJunction junction;

  /// The road.
  final TrafficRoad road;

  /// Whether this is the road's end (else its start).
  final bool atRoadEnd;

  /// Unit, level: the way the road leaves the junction.
  final Vector3 direction;

  /// Its index in [TrafficJunction.approaches] (by angle round it).
  int index = 0;

  /// Its road's rank.
  int get rank => road.comp.rank;

  /// Whether it gives way here (a minor road under signs).
  bool minor = false;

  /// Its lights' phase, under lights.
  int phase = -1;

  /// Its lanes into and out of the junction.
  final List<TrafficPath> incoming = [], outgoing = [];

  /// How far from the junction's middle its lanes stop, its crossing's near
  /// and far edges, and its stop line (metres, along the road).
  double box = 0, crosswalkFrom = 0, crosswalkTo = 0, stopLine = 0;

  /// Whether it has a zebra crossing.
  bool get hasCrosswalk => crosswalkTo > crosswalkFrom;

  /// Which way it leaves the junction, as a compass bearing
  /// ([TrafficBearing]): what turn bans and light phases name it by.
  double get bearing => TrafficBearing.of(direction.x, direction.z);

  /// Where each of its incoming lanes may go: bits of [TrafficMoves],
  /// innermost first ([Road3DComponent.arrowsAtEnd] or
  /// [Road3DComponent.arrowsAtStart]); empty or 0 picks.
  List<int> get arrows => road.comp.arrowsAt(atEnd: atRoadEnd);

  /// The turns banned from it ([TrafficMoves]).
  int get banned => junction.comp?.bannedAt(bearing) ?? 0;
}

/// Where roads meet (or a dead end, where a road just ends and cars turn
/// round): its approaches, the connections through it and who goes when.
final class TrafficJunction {
  TrafficJunction._(this.index, this.entity, this.comp, this.centre, {this.deadEnd = false});

  /// Its index in [TrafficNetwork.junctions].
  final int index;

  /// Its entity, when it has one (not a dead end or two roads simply
  /// meeting end to end).
  final Entity? entity;

  /// Its settings, when it has them.
  final Junction3DComponent? comp;

  /// Its middle.
  Vector3 centre;

  /// Whether it is a road's dead end.
  final bool deadEnd;

  /// How it is controlled (auto worked out).
  JunctionControl control = JunctionControl.uncontrolled;

  /// The roads' ends, by angle round it.
  final List<TrafficApproach> approaches = [];

  /// The turns through it.
  final List<TrafficPath> connections = [];

  /// Its lights, under [JunctionControl.lights].
  TrafficSignals? signals;

  /// How far from its middle its roads' lanes stop.
  double box = 0;

  /// Cars stopped at an all-way stop's lines, in the order they stopped.
  final List<TrafficAgent> waiting = [];

  /// What [approach] may do now for a turn of [turn] (its main lamps
  /// with none): green (go, giving way as its turn must), amber or red.
  SignalState signalFor(TrafficApproach approach, {TurnKind? turn}) =>
      signals?.stateOf(approach.index, turn: turn) ?? SignalState.green;

  /// The approach whose bearing ([TrafficBearing]) is nearest [bearing],
  /// within [TrafficBearing.reach]; null when none is.
  TrafficApproach? approachAt(double bearing) {
    TrafficApproach? best;
    var nearest = TrafficBearing.reach;
    for (final a in approaches) {
      final d = TrafficBearing.apart(a.bearing, bearing);
      if (d <= nearest) {
        nearest = d;
        best = a;
      }
    }
    return best;
  }

  /// Whether cars from [approach] must stop at the line before going.
  bool mustStop(TrafficApproach approach) =>
      control == JunctionControl.allWayStop || (control == JunctionControl.stop && approach.minor);
}

/// A city's roads as cars drive them: lanes along roads, connections through
/// junctions, who gives way to whom, and lights — built from the scene's
/// [Road3DComponent]s and [Junction3DComponent]s, in the world's coordinates.
final class TrafficNetwork {
  TrafficNetwork._(this.side);

  /// Which side traffic keeps to.
  final DrivingSide side;

  /// The roads.
  final List<TrafficRoad> roads = [];

  /// The junctions, dead ends among them.
  final List<TrafficJunction> junctions = [];

  /// Every lane and connection.
  final List<TrafficPath> paths = [];

  /// Where people walk: sidewalks, corners and crossings, and where they
  /// meet.
  final List<Walkway> walkways = [];

  /// See [walkways].
  final List<WalkNode> walkNodes = [];

  /// What it was built from ([TrafficNetwork.gather]'s key); equal while
  /// the roads stay the same.
  Object? key;

  /// The lanes alone.
  Iterable<TrafficPath> get lanes => paths.where((p) => p.kind == TrafficPathKind.lane);

  /// The connections alone.
  Iterable<TrafficPath> get connections => paths.where((p) => p.kind == TrafficPathKind.connection);

  /// The lanes' total length, metres.
  double get laneLength => lanes.fold(0.0, (a, p) => a + p.length);

  // A grid of the paths' segments, 16 m cells, for finding paths near a point.
  static const double _cell = 16;
  final Map<int, List<TrafficPath>> _grid = {};

  static int _cellKey(int x, int z) => (x & 0xFFFFF) << 20 | (z & 0xFFFFF);

  /// The paths with a segment within about [radius] of ([x], [z]).
  List<TrafficPath> pathsNear(double x, double z, double radius) {
    final out = <TrafficPath>{};
    final x0 = ((x - radius) / _cell).floor(), x1 = ((x + radius) / _cell).floor();
    final z0 = ((z - radius) / _cell).floor(), z1 = ((z + radius) / _cell).floor();
    for (var cx = x0; cx <= x1; cx++) {
      for (var cz = z0; cz <= z1; cz++) {
        final list = _grid[_cellKey(cx, cz)];
        if (list != null) out.addAll(list);
      }
    }
    return out.toList();
  }

  void _index() {
    _grid.clear();
    for (final p in paths) {
      final pts = p.points;
      final seen = <int>{};
      for (var i = 0; i + 3 < pts.length; i += 3) {
        final ax = pts[i], az = pts[i + 2], bx = pts[i + 3], bz = pts[i + 5];
        final x0 = (math.min(ax, bx) / _cell).floor(), x1 = (math.max(ax, bx) / _cell).floor();
        final z0 = (math.min(az, bz) / _cell).floor(), z1 = (math.max(az, bz) / _cell).floor();
        for (var cx = x0; cx <= x1; cx++) {
          for (var cz = z0; cz <= z1; cz++) {
            final k = _cellKey(cx, cz);
            if (seen.add(k)) (_grid[k] ??= []).add(p);
          }
        }
      }
    }
  }

  /// The lane nearest [point] within [maxSide] metres of it (and its
  /// distance along, and how far to its side), or null.
  ({TrafficPath path, double distance, double side})? nearestLane(Vector3 point, {double maxSide = 3, bool lanesOnly = true}) {
    ({TrafficPath path, double distance, double side})? best;
    var bestOff = double.infinity;
    for (final p in pathsNear(point.x, point.z, maxSide + 1)) {
      if (lanesOnly && p.kind != TrafficPathKind.lane) continue;
      final n = p.nearest(point);
      // How far off it really is: past one of its ends, more than to its
      // side.
      p.positionAt(n.distance, _near);
      final dx = point.x - _near.x, dz = point.z - _near.z;
      final off = math.sqrt(dx * dx + dz * dz);
      if (off > maxSide || off >= bestOff) continue;
      bestOff = off;
      best = (path: p, distance: n.distance, side: n.side);
    }
    return best;
  }

  final Vector3 _near = Vector3.zero();

  /// Moves it all back by [by] (the world's origin shifted).
  void shift(Vector3 by) {
    for (final r in roads) {
      r._shift(by);
    }
    for (final p in paths) {
      p.shift(by);
    }
    for (final j in junctions) {
      j.centre = j.centre - by;
    }
    Walkways.shift(this, by);
    _index();
  }

  /// The walkway nearest [point] within [reach] metres (level), its distance
  /// along and side, or null.
  ({Walkway way, double distance, double side})? nearestWalkway(Vector3 point, {double reach = 6}) {
    ({Walkway way, double distance, double side})? best;
    var bestD = reach * reach;
    final q = Vector3.zero();
    for (final w in walkways) {
      final n = w.nearest(point);
      w.positionAt(n.distance, q);
      final dx = q.x - point.x, dz = q.z - point.z;
      final d = dx * dx + dz * dz;
      if (d < bestD) {
        bestD = d;
        best = (way: w, distance: n.distance, side: n.side);
      }
    }
    return best;
  }

  /// A key equal while [world]'s roads and junctions stay the same: cheap,
  /// asked each step.
  static Object keyOf(World world) {
    final key = <Object?>[];
    var side = DrivingSide.right;
    for (final e in world.query(const [TrafficSettings3DComponent])) {
      side = e.getComponent<TrafficSettings3DComponent>()!.drivingSide;
      break;
    }
    key.add(side);
    for (final e in world.query(const [Road3DComponent, Spline3DComponent, TransformComponent])) {
      if (!e.isActiveInHierarchy) continue;
      key
        ..add(e.id)
        ..add(e.getComponent<Spline3DComponent>()!.shapeKey)
        ..add(e.getComponent<Road3DComponent>()!.roadKey)
        ..addAll(_transformKey(e.getComponent<TransformComponent>()!));
    }
    for (final e in world.query(const [Junction3DComponent, TransformComponent])) {
      if (!e.isActiveInHierarchy) continue;
      final t = e.getComponent<TransformComponent>()!;
      key
        ..add(e.id)
        ..add(e.getComponent<Junction3DComponent>()!.junctionKey)
        ..add(t.position.x)
        ..add(t.position.y)
        ..add(t.position.z);
    }
    return _ListKey(key);
  }

  /// [world]'s roads and junctions, as [build] takes them, and a key equal
  /// while they stay the same ([keyOf]).
  static ({List<TrafficRoadInput> roads, List<TrafficJunctionInput> junctions, DrivingSide side, Object key}) gather(World world) {
    final roads = <TrafficRoadInput>[];
    final junctions = <TrafficJunctionInput>[];
    final key = <Object?>[];
    var side = DrivingSide.right;
    for (final e in world.query(const [TrafficSettings3DComponent])) {
      side = e.getComponent<TrafficSettings3DComponent>()!.drivingSide;
      break;
    }
    key.add(side);
    final m = Matrix4.identity();
    for (final e in world.query(const [Road3DComponent, Spline3DComponent, TransformComponent])) {
      if (!e.isActiveInHierarchy) continue;
      final road = e.getComponent<Road3DComponent>()!;
      final spline = e.getComponent<Spline3DComponent>()!;
      final t = e.getComponent<TransformComponent>()!;
      key
        ..add(e.id)
        ..add(spline.shapeKey)
        ..add(road.roadKey)
        ..addAll(_transformKey(t));
      t.localToWorldInto(m);
      final path = SplinePath.of(spline, perSegment: 12);
      if (path.positions.length < 2) continue;
      final positions = <Vector3>[];
      final rights = <Vector3>[];
      for (var i = 0; i < path.positions.length; i++) {
        final at = Vector3.zero();
        m.transformPointInto(path.positions[i], at);
        positions.add(at);
        final right = path.tangents[i].cross(path.ups[i]);
        final w = Vector3.zero();
        m.transformDirectionInto(right, w);
        rights.add(w..normalize());
      }
      _thin(positions, rights);
      roads.add(TrafficRoadInput(entity: e, road: road, positions: positions, rights: rights, closed: spline.closed));
    }
    for (final e in world.query(const [Junction3DComponent, TransformComponent])) {
      if (!e.isActiveInHierarchy) continue;
      final j = e.getComponent<Junction3DComponent>()!;
      final t = e.getComponent<TransformComponent>()!;
      key
        ..add(e.id)
        ..add(j.junctionKey)
        ..add(t.position.x)
        ..add(t.position.y)
        ..add(t.position.z);
      junctions.add(TrafficJunctionInput(entity: e, junction: j, centre: Vector3.copy(t.position)));
    }
    return (roads: roads, junctions: junctions, side: side, key: keyOf(world));
  }

  /// Leaves out the points a straight stretch does without: a straight
  /// street is a few cross-sections to mesh, drive and collide with, not
  /// twelve for each of its spline's segments.
  static void _thin(List<Vector3> points, List<Vector3> rights) {
    const off = 1e-3, turn = 1e-3, longest = 48.0;
    final n = points.length;
    if (n < 3) return;
    // Whether every point between [a] and [b] lies on the line from one to
    // the other, its cross-section turned as theirs.
    bool straight(int a, int b) {
      final from = points[a], way = points[b] - from;
      final length = way.length;
      if (length > longest || length < 1e-6) return false;
      way.scale(1 / length);
      final p = Vector3.zero();
      for (var i = a + 1; i <= b; i++) {
        if ((rights[i].x - rights[a].x).abs() > turn || (rights[i].y - rights[a].y).abs() > turn || (rights[i].z - rights[a].z).abs() > turn) return false;
        p
          ..setFrom(points[i])
          ..sub(from);
        final along = p.dot(way);
        p.setValues(p.x - way.x * along, p.y - way.y * along, p.z - way.z * along);
        if (p.length > off) return false;
      }
      return true;
    }

    var kept = 1, a = 0;
    for (var b = 2; b <= n; b++) {
      if (b < n && straight(a, b)) continue;
      a = b - 1;
      points[kept] = points[a];
      rights[kept] = rights[a];
      kept++;
    }
    points.length = kept;
    rights.length = kept;
  }

  static List<Object> _transformKey(TransformComponent t) => [
    t.position.x,
    t.position.y,
    t.position.z,
    t.eulerX,
    t.eulerY,
    t.angle,
    t.scale.x,
    t.scale.y,
    t.scale.z,
  ];

  /// [world]'s network.
  static TrafficNetwork of(World world) {
    final g = gather(world);
    return build(roads: g.roads, junctions: g.junctions, side: g.side)..key = g.key;
  }

  /// Builds a network: roads' ends within reach of a junction join it (two
  /// ends meeting with no junction join each other; any other end is a dead
  /// end), lanes run between the junctions' boxes, and connections join
  /// each lane in to the lanes out its turns may take.
  static TrafficNetwork build({
    required List<TrafficRoadInput> roads,
    required List<TrafficJunctionInput> junctions,
    DrivingSide side = DrivingSide.right,
  }) {
    final net = TrafficNetwork._(side);
    // Roads.
    for (final input in roads) {
      final n = input.positions.length;
      final centre = Float64List(n * 3), rights = Float64List(n * 3), along = Float64List(n);
      for (var i = 0; i < n; i++) {
        final p = input.positions[i], r = input.rights[i];
        centre
          ..[i * 3] = p.x
          ..[i * 3 + 1] = p.y
          ..[i * 3 + 2] = p.z;
        rights
          ..[i * 3] = r.x
          ..[i * 3 + 1] = r.y
          ..[i * 3 + 2] = r.z;
        if (i > 0) along[i] = along[i - 1] + input.positions[i].distanceTo(input.positions[i - 1]);
      }
      final road = TrafficRoad._(net.roads.length, input.entity, input.road, centre, rights, along, input.closed);
      road.end = road.length;
      net.roads.add(road);
    }
    // Junctions, and the road ends they take.
    for (final input in junctions) {
      net.junctions.add(TrafficJunction._(net.junctions.length, input.entity, input.junction, Vector3.copy(input.centre)));
    }
    // Each by the squares its reach covers, so a road's end is held against
    // those near it only.
    const cell = 32.0;
    double reachOf(TrafficJunction j) => math.max(j.comp!.radius, 5.0);
    final near = <(int, int), List<TrafficJunction>>{};
    for (final j in net.junctions) {
      if (j.deadEnd || j.comp == null) continue;
      final reach = reachOf(j), c = j.centre;
      for (var x = ((c.x - reach) / cell).floor(); x <= ((c.x + reach) / cell).floor(); x++) {
        for (var z = ((c.z - reach) / cell).floor(); z <= ((c.z + reach) / cell).floor(); z++) {
          (near[(x, z)] ??= []).add(j);
        }
      }
    }
    final loose = <(TrafficRoad, bool)>[];
    final p = Vector3.zero(), r = Vector3.zero();
    for (final road in net.roads) {
      if (road.closed || road.length < 1) continue;
      for (final atEnd in [false, true]) {
        road.frameAt(atEnd ? road.length : 0, p, r);
        TrafficJunction? best;
        var bestD = double.infinity;
        for (final j in near[((p.x / cell).floor(), (p.z / cell).floor())] ?? const <TrafficJunction>[]) {
          final d = _level(p, j.centre);
          if (d <= reachOf(j) && d < bestD) {
            best = j;
            bestD = d;
          }
        }
        if (best == null) {
          loose.add((road, atEnd));
        } else if (atEnd) {
          road.endJunction = best;
        } else {
          road.startJunction = best;
        }
      }
    }
    // Loose ends meeting each other join at a plain junction; the rest are
    // dead ends.
    final used = <int>{};
    for (var a = 0; a < loose.length; a++) {
      if (used.contains(a)) continue;
      final (ra, ea) = loose[a];
      ra.frameAt(ea ? ra.length : 0, p, r);
      final at = Vector3.copy(p);
      final group = [a];
      for (var b = a + 1; b < loose.length; b++) {
        if (used.contains(b)) continue;
        final (rb, eb) = loose[b];
        rb.frameAt(eb ? rb.length : 0, p, r);
        if (_level(p, at) < 1.5) group.add(b);
      }
      used.addAll(group);
      final j = TrafficJunction._(net.junctions.length, null, null, at, deadEnd: group.length == 1);
      net.junctions.add(j);
      for (final g in group) {
        final (road, atEnd) = loose[g];
        if (atEnd) {
          road.endJunction = j;
        } else {
          road.startJunction = j;
        }
      }
    }
    // Each junction's box, and its roads trimmed to it.
    final endsAt = <TrafficJunction, List<(TrafficRoad, bool)>>{};
    for (final road in net.roads) {
      for (final (j, atEnd) in [(road.startJunction, false), (road.endJunction, true)]) {
        if (j != null) (endsAt[j] ??= []).add((road, atEnd));
      }
    }
    for (final j in net.junctions) {
      final ends = endsAt[j];
      if (ends == null) continue;
      var box = 0.0, crosswalk = 0.0;
      for (final (road, atEnd) in ends) {
        box = math.max(box, road.comp.halfAsphalt);
        if (road.comp.crosswalkAt(atEnd: atEnd) && road.comp.sidewalkWidth > 0) crosswalk = math.max(crosswalk, road.comp.sidewalkWidth);
      }
      if (j.comp != null) box = j.comp!.radius > 0 ? j.comp!.radius : box + j.comp!.cornerRadius;
      if (j.comp == null) {
        box = 0;
        crosswalk = 0;
      }
      j.box = box;
      for (final (road, atEnd) in ends) {
        final trim = _trim(road, j.centre, box, fromEnd: atEnd);
        if (atEnd) {
          road.end = trim;
        } else {
          road.start = trim;
        }
        final approach = TrafficApproach._(j, road, atEnd, Vector3.zero());
        road.frameAt(trim, p, r);
        final dir = Vector3(p.x - j.centre.x, 0, p.z - j.centre.z);
        if (dir.lengthSquared < 1e-6) {
          // A dead end: the way the road leaves is back along it.
          final q = Vector3.zero();
          road.frameAt(atEnd ? trim - 1 : trim + 1, q, r);
          dir.setValues(q.x - p.x, 0, q.z - p.z);
        }
        dir.normalize();
        approach.direction.setFrom(dir);
        // Its own end's zebra, as wide as the junction's widest.
        final zebra = road.comp.crosswalkAt(atEnd: atEnd) && road.comp.sidewalkWidth > 0 ? crosswalk : 0.0;
        approach
          ..box = box
          ..crosswalkFrom = box
          ..crosswalkTo = box + zebra
          ..stopLine = box + (zebra > 0 ? zebra + 0.8 : (j.deadEnd ? 0 : 1.0));
        j.approaches.add(approach);
      }
      j.approaches.sort((a, b) => math.atan2(a.direction.x, a.direction.z).compareTo(math.atan2(b.direction.x, b.direction.z)));
      for (var i = 0; i < j.approaches.length; i++) {
        j.approaches[i].index = i;
      }
    }
    // Lanes.
    for (final road in net.roads) {
      if (road.end - road.start < 1) continue;
      _lanes(net, road);
    }
    for (final j in net.junctions) {
      for (final a in j.approaches) {
        final road = a.road;
        // Into the junction: forward lanes at the road's end, backward ones
        // at its start.
        a.incoming.addAll(a.atRoadEnd ? road.forwardLanes : road.backwardLanes);
        a.outgoing.addAll(a.atRoadEnd ? road.backwardLanes : road.forwardLanes);
        for (final lane in a.incoming) {
          lane
            ..endApproach = a
            ..stopLine = math.max(0, lane.length - (a.stopLine - a.box));
        }
        for (final lane in a.outgoing) {
          lane.startApproach = a;
        }
      }
      _control(j, side);
      _connect(net, j, side);
      _conflicts(j, side);
    }
    Walkways.build(net);
    net._index();
    return net;
  }

  static double _level(Vector3 a, Vector3 b) {
    final dx = a.x - b.x, dz = a.z - b.z;
    return math.sqrt(dx * dx + dz * dz);
  }

  /// How far along [road] it leaves the circle of [radius] round [centre]
  /// (from its end when [fromEnd]).
  static double _trim(TrafficRoad road, Vector3 centre, double radius, {required bool fromEnd}) {
    if (radius <= 0) return fromEnd ? road.length : 0;
    final p = Vector3.zero(), r = Vector3.zero();
    final n = road.pointCount;
    double distAt(int i) {
      road.frameAt(road.alongAt(i), p, r);
      return _level(p, centre);
    }

    if (!fromEnd) {
      var prev = distAt(0);
      for (var i = 1; i < n; i++) {
        final d = distAt(i);
        if (d >= radius) {
          final f = (d - prev).abs() < 1e-9 ? 1.0 : ((radius - prev) / (d - prev)).clamp(0.0, 1.0);
          return road.alongAt(i - 1) + (road.alongAt(i) - road.alongAt(i - 1)) * f;
        }
        prev = d;
      }
      return road.length;
    }
    var prev = distAt(n - 1);
    for (var i = n - 2; i >= 0; i--) {
      final d = distAt(i);
      if (d >= radius) {
        final f = (d - prev).abs() < 1e-9 ? 1.0 : ((radius - prev) / (d - prev)).clamp(0.0, 1.0);
        return road.alongAt(i + 1) - (road.alongAt(i + 1) - road.alongAt(i)) * f;
      }
      prev = d;
    }
    return 0;
  }

  static void _lanes(TrafficNetwork net, TrafficRoad road) {
    final c = road.comp;
    final sideSign = net.side == DrivingSide.right ? 1.0 : -1.0;
    // The centre line's distances from start to end, its own points between.
    final ds = <double>[road.start];
    for (var i = 0; i < road.pointCount; i++) {
      final d = road.alongAt(i);
      if (d > road.start + 0.05 && d < road.end - 0.05) ds.add(d);
    }
    ds.add(road.end);
    final p = Vector3.zero(), r = Vector3.zero();
    TrafficPath lane(double offset, bool forward, int k) {
      final order = forward ? ds : ds.reversed.toList();
      final pts = Float64List(order.length * 3);
      final along = Float64List(order.length);
      for (var i = 0; i < order.length; i++) {
        road.frameAt(order[i], p, r);
        pts
          ..[i * 3] = p.x + r.x * offset
          ..[i * 3 + 1] = p.y + r.y * offset
          ..[i * 3 + 2] = p.z + r.z * offset;
        along[i] = order[i];
      }
      final path = TrafficPath(
        id: net.paths.length,
        kind: TrafficPathKind.lane,
        points: pts,
        speedLimit: c.speedLimit,
        width: c.laneWidth,
        road: road,
        forward: forward,
        laneIndex: k,
      )..roadAlong = along;
      path.stopLine = path.length;
      net.paths.add(path);
      return path;
    }

    for (var k = 0; k < c.lanesForward; k++) {
      road.forwardLanes.add(lane(sideSign * (c.median / 2 + c.laneWidth * (k + 0.5)), true, k));
    }
    for (var k = 0; k < c.lanesBackward; k++) {
      road.backwardLanes.add(lane(-sideSign * (c.median / 2 + c.laneWidth * (k + 0.5)), false, k));
    }
    for (final lanes in [road.forwardLanes, road.backwardLanes]) {
      for (var k = 0; k < lanes.length; k++) {
        if (k + 1 < lanes.length) lanes[k].outer = lanes[k + 1];
        if (k > 0) lanes[k].inner = lanes[k - 1];
      }
    }
    if (road.forwardLanes.isNotEmpty && road.backwardLanes.isNotEmpty) {
      road.forwardLanes.first.oncoming = road.backwardLanes.first;
      road.backwardLanes.first.oncoming = road.forwardLanes.first;
    }
  }

  /// Works out [j]'s control, minor roads and lights.
  static void _control(TrafficJunction j, DrivingSide side) {
    final comp = j.comp;
    final approaches = j.approaches;
    var control = comp?.control ?? JunctionControl.uncontrolled;
    final ranks = approaches.map((a) => a.rank).toSet();
    if (control == JunctionControl.auto) {
      final wide = approaches.any((a) => a.road.comp.lanesForward >= 2 || a.road.comp.lanesBackward >= 2);
      if (approaches.length <= 2) {
        control = JunctionControl.uncontrolled;
      } else if (ranks.length > 1) {
        control = JunctionControl.giveWay;
      } else if (approaches.length >= 4 && wide) {
        control = JunctionControl.lights;
      } else {
        control = JunctionControl.allWayStop;
      }
    }
    if (j.deadEnd) control = JunctionControl.uncontrolled;
    j.control = control;
    final top = ranks.isEmpty ? 0 : ranks.reduce(math.max);
    for (final a in approaches) {
      a.minor = (control == JunctionControl.stop || control == JunctionControl.giveWay) && (a.rank < top || ranks.length == 1);
    }
    if (control != JunctionControl.lights || approaches.isEmpty) return;
    // By hand: each phase's roads matched by bearing, their moves made
    // turns.
    final custom = <SignalPhase>[];
    for (final phase in comp?.phases ?? const <TrafficLightPhase>[]) {
      final moves = <int, int>{};
      for (final m in phase.moves) {
        final a = j.approachAt(m.bearing);
        if (a == null) continue;
        var bits = 0;
        for (final kind in TurnKind.values) {
          if (m.moves & TrafficMoves.of(kind, side) != 0) bits |= SignalPhase.bit(kind);
        }
        moves[a.index] = (moves[a.index] ?? 0) | bits;
      }
      if (moves.isNotEmpty) custom.add(SignalPhase(moves, green: phase.green));
    }
    if (custom.isNotEmpty) {
      for (var i = 0; i < custom.length; i++) {
        for (final a in custom[i].moves.keys) {
          if (approaches[a].phase < 0) approaches[a].phase = i;
        }
      }
      j.signals = TrafficSignals(
        custom,
        amber: comp?.amberTime ?? 3,
        allRed: comp?.allRedTime ?? 1.5,
        offset: comp?.offset ?? 0,
      );
      return;
    }
    final phases = <List<int>>[];
    final phasing = comp?.phasing ?? LightPhasing.pairs;
    if (phasing == LightPhasing.eachRoad) {
      for (final a in approaches) {
        phases.add([a.index]);
      }
    } else {
      final done = <int>{};
      for (final a in approaches) {
        if (done.contains(a.index)) continue;
        TrafficApproach? partner;
        var most = -0.7;
        for (final b in approaches) {
          if (identical(a, b) || done.contains(b.index)) continue;
          final d = a.direction.dot(b.direction);
          if (d < most) {
            most = d;
            partner = b;
          }
        }
        done.add(a.index);
        if (partner != null) done.add(partner.index);
        phases.add([a.index, ?partner?.index]);
      }
    }
    for (var i = 0; i < phases.length; i++) {
      for (final a in phases[i]) {
        approaches[a].phase = i;
      }
    }
    j.signals = TrafficSignals.ofApproaches(
      phases,
      green: comp?.greenTime ?? 12,
      amber: comp?.amberTime ?? 3,
      allRed: comp?.allRedTime ?? 1.5,
      offset: comp?.offset ?? 0,
    );
  }

  /// Which way [b] turns from [a] (level, unit): negative to the right.
  static double _turnAngle(Vector3 a, Vector3 b) => math.atan2(a.x * b.z - a.z * b.x, a.x * b.x + a.z * b.z);

  static TurnKind _kind(double angle, DrivingSide side) {
    if (angle.abs() < 0.6) return TurnKind.straight;
    if (angle.abs() > 2.6) return TurnKind.uTurn;
    final right = angle < 0;
    return right == (side == DrivingSide.right) ? TurnKind.near : TurnKind.far;
  }

  static Vector3 _levelTangent(TrafficPath lane, {required bool atEnd}) {
    final t = lane.tangentAt(atEnd ? lane.length : 0, Vector3.zero());
    t.y = 0;
    return t..normalize();
  }

  /// The connections through [j].
  static void _connect(TrafficNetwork net, TrafficJunction j, DrivingSide side) {
    final made = <TrafficPath, List<TrafficPath>>{};
    for (final a in j.approaches) {
      if (a.incoming.isEmpty) continue;
      final hIn = _levelTangent(a.incoming.first, atEnd: true);
      for (final b in j.approaches) {
        if (b.outgoing.isEmpty) continue;
        final same = identical(a, b);
        // A U-turn only where the road just ends, or where a lane's arrows
        // say.
        final arrowsTurnBack = a.arrows.any((m) => m & TrafficMoves.uTurn != 0);
        if (same && !j.deadEnd && !arrowsTurnBack) continue;
        final hOut = _levelTangent(b.outgoing.first, atEnd: false);
        final angle = _turnAngle(hIn, hOut);
        var kind = _kind(angle, side);
        if (same) kind = TurnKind.uTurn;
        if (kind == TurnKind.uTurn && !j.deadEnd && !(same && arrowsTurnBack)) continue;
        final nIn = a.incoming.length, nOut = b.outgoing.length;
        final move = TrafficMoves.of(kind, side);
        if (a.banned & move != 0) continue;
        final pairs = _lanePairs(a.arrows, kind, move, nIn, nOut);
        for (final (i, o) in pairs) {
          final c = _curve(net, j, a.incoming[i], b.outgoing[o], kind);
          (made[a.incoming[i]] ??= []).add(c);
        }
      }
    }
    // A lane left with nowhere to go takes the straightest way out, a
    // banned one only when there is no other.
    for (final a in j.approaches) {
      for (final lane in a.incoming) {
        if (made.containsKey(lane)) continue;
        TrafficApproach? best;
        var bestAngle = double.infinity;
        final hIn = _levelTangent(lane, atEnd: true);
        for (final b in j.approaches) {
          if (b.outgoing.isEmpty || (identical(a, b) && !j.deadEnd)) continue;
          final turn = _turnAngle(hIn, _levelTangent(b.outgoing.first, atEnd: false));
          final banned = a.banned & TrafficMoves.of(identical(a, b) ? TurnKind.uTurn : _kind(turn, side), side) != 0;
          final angle = turn.abs() + (banned ? 10 : 0);
          if (angle < bestAngle) {
            bestAngle = angle;
            best = b;
          }
        }
        if (best == null) continue;
        final o = math.min(lane.laneIndex, best.outgoing.length - 1);
        final kind = identical(best, a) ? TurnKind.uTurn : _kind(_turnAngle(hIn, _levelTangent(best.outgoing[o], atEnd: false)), side);
        made[lane] = [_curve(net, j, lane, best.outgoing[o], kind)];
      }
    }
  }

  /// Which incoming lane turns into which outgoing one, for a turn of
  /// [kind] ([move] in [TrafficMoves]) from [nIn] lanes into [nOut]: as
  /// [arrows] say where they say (innermost lane first), else straight on
  /// from every lane, a near turn from the outermost and a far turn from
  /// the innermost. Several lanes turning take as many lanes out, the
  /// same side outermost.
  static List<(int, int)> _lanePairs(List<int> arrows, TurnKind kind, int move, int nIn, int nOut) {
    if (nIn == 0 || nOut == 0) return const [];
    bool auto(int i) => switch (kind) {
      TurnKind.straight || TurnKind.uTurn => true,
      TurnKind.near => i == nIn - 1,
      TurnKind.far => i == 0,
    };
    final from = [
      for (var i = 0; i < nIn; i++)
        if (i < arrows.length && arrows[i] != 0 ? arrows[i] & move != 0 : auto(i)) i,
    ];
    if (from.isEmpty) return const [];
    switch (kind) {
      case TurnKind.straight:
      case TurnKind.uTurn:
        return [for (final i in from) (i, math.min(i, nOut - 1))];
      case TurnKind.near:
        // Outermost into outermost, inward.
        final out = from.reversed.toList();
        return [for (var k = 0; k < out.length; k++) (out[k], math.max(0, nOut - 1 - k))];
      case TurnKind.far:
        // Innermost into innermost, outward.
        return [for (var k = 0; k < from.length; k++) (from[k], math.min(k, nOut - 1))];
    }
  }

  static TrafficPath _curve(TrafficNetwork net, TrafficJunction j, TrafficPath from, TrafficPath to, TurnKind kind) {
    final p0 = from.positionAt(from.length, Vector3.zero());
    final p3 = to.positionAt(0, Vector3.zero());
    final h0 = from.tangentAt(from.length, Vector3.zero());
    final h3 = to.tangentAt(0, Vector3.zero());
    final chord = p0.distanceTo(p3);
    final k = switch (kind) {
      TurnKind.straight => chord / 3,
      TurnKind.uTurn => math.max(chord * 0.9, 3.0),
      _ => chord * 0.39,
    };
    final c1 = p0 + h0 * k, c2 = p3 - h3 * k;
    final n = math.max(8, (chord * 1.5).ceil() + 2);
    final pts = Float64List(n * 3);
    for (var i = 0; i < n; i++) {
      final t = i / (n - 1), u = 1 - t;
      final b0 = u * u * u, b1 = 3 * u * u * t, b2 = 3 * u * t * t, b3 = t * t * t;
      pts
        ..[i * 3] = p0.x * b0 + c1.x * b1 + c2.x * b2 + p3.x * b3
        ..[i * 3 + 1] = p0.y * b0 + c1.y * b1 + c2.y * b2 + p3.y * b3
        ..[i * 3 + 2] = p0.z * b0 + c1.z * b1 + c2.z * b2 + p3.z * b3;
    }
    final path = TrafficPath(
      id: net.paths.length,
      kind: TrafficPathKind.connection,
      points: pts,
      speedLimit: math.min(from.speedLimit, to.speedLimit),
      width: math.min(from.width, to.width),
      junction: j,
      turn: kind,
    )
      ..from = from
      ..to = to;
    from.next.add(path);
    path.next.add(to);
    path.previous.add(from);
    to.previous.add(path);
    net.paths.add(path);
    j.connections.add(path);
    return path;
  }

  /// Where [j]'s connections cross or merge, and who gives way.
  static void _conflicts(TrafficJunction j, DrivingSide side) {
    final cs = j.connections;
    final boxes = [for (final c in cs) _boxOf(c)];
    for (var x = 0; x < cs.length; x++) {
      for (var y = x + 1; y < cs.length; y++) {
        final a = cs[x], b = cs[y];
        if (identical(a.from, b.from)) continue;
        double? at, otherAt;
        var merge = false;
        if (identical(a.to, b.to)) {
          merge = true;
          at = math.max(0, a.length - 1);
          otherAt = math.max(0, b.length - 1);
        } else {
          final hit = _meet(a, b, boxes[x], boxes[y]);
          if (hit == null) continue;
          (at, otherAt) = hit;
        }
        a.conflicts.add(TrafficConflict(b, at, otherAt, yields: _yields(a, b, j, side), merge: merge));
        b.conflicts.add(TrafficConflict(a, otherAt, at, yields: _yields(b, a, j, side), merge: merge));
      }
    }
  }

  /// How near two paths' middles come for them to be in each other's way.
  static const double _meetReach = 2;

  /// The level box round [path], all of it.
  static (double, double, double, double) _boxOf(TrafficPath path) {
    final p = path.points;
    var x0 = double.infinity, z0 = double.infinity, x1 = double.negativeInfinity, z1 = double.negativeInfinity;
    for (var i = 0; i + 2 < p.length; i += 3) {
      x0 = math.min(x0, p[i]);
      x1 = math.max(x1, p[i]);
      z0 = math.min(z0, p[i + 2]);
      z1 = math.max(z1, p[i + 2]);
    }
    return (x0, z0, x1, z1);
  }

  /// Where [a] and [b], in the boxes [boxA] and [boxB], cross (level), or
  /// first come within 2 m of each other: how far along each.
  static (double, double)? _meet(TrafficPath a, TrafficPath b, (double, double, double, double) boxA, (double, double, double, double) boxB) {
    const reach = _meetReach;
    final (ax0, az0, ax1, az1) = boxA;
    final (bx0, bz0, bx1, bz1) = boxB;
    if (ax0 - reach > bx1 || bx0 - reach > ax1 || az0 - reach > bz1 || bz0 - reach > az1) return null;
    final pa = a.points, pb = b.points;
    final na = a.pointCount, nb = b.pointCount;
    var close = double.infinity;
    (double, double)? closest;
    for (var i = 0; i < na - 1; i++) {
      final ax = pa[i * 3], az = pa[i * 3 + 2], bx = pa[i * 3 + 3], bz = pa[i * 3 + 5];
      // Nothing outside this can meet it, or come near enough to matter.
      final x0 = (ax < bx ? ax : bx) - reach, x1 = (ax < bx ? bx : ax) + reach;
      final z0 = (az < bz ? az : bz) - reach, z1 = (az < bz ? bz : az) + reach;
      if (x0 > bx1 || x1 < bx0 || z0 > bz1 || z1 < bz0) continue;
      for (var k = 0; k < nb - 1; k++) {
        final cx = pb[k * 3], cz = pb[k * 3 + 2], dx = pb[k * 3 + 3], dz = pb[k * 3 + 5];
        if ((cx < x0 && dx < x0) || (cx > x1 && dx > x1) || (cz < z0 && dz < z0) || (cz > z1 && dz > z1)) continue;
        final rX = bx - ax, rZ = bz - az, sX = dx - cx, sZ = dz - cz;
        final den = rX * sZ - rZ * sX;
        if (den.abs() > 1e-12) {
          final t = ((cx - ax) * sZ - (cz - az) * sX) / den;
          final u = ((cx - ax) * rZ - (cz - az) * rX) / den;
          if (t >= 0 && t <= 1 && u >= 0 && u <= 1) {
            return (
              a.distanceAt(i) + (a.distanceAt(i + 1) - a.distanceAt(i)) * t,
              b.distanceAt(k) + (b.distanceAt(k + 1) - b.distanceAt(k)) * u,
            );
          }
        }
        // How near their ends come.
        final d = _segPoint(cx, cz, ax, az, bx, bz);
        if (d.$1 < close) {
          close = d.$1;
          closest = (a.distanceAt(i) + (a.distanceAt(i + 1) - a.distanceAt(i)) * d.$2, b.distanceAt(k));
        }
      }
    }
    return close < reach * reach ? closest : null;
  }

  static (double, double) _segPoint(double px, double pz, double ax, double az, double bx, double bz) {
    final ex = bx - ax, ez = bz - az;
    final l2 = ex * ex + ez * ez;
    final t = l2 <= 0 ? 0.0 : (((px - ax) * ex + (pz - az) * ez) / l2).clamp(0.0, 1.0);
    final dx = px - (ax + ex * t), dz = pz - (az + ez * t);
    return (dx * dx + dz * dz, t);
  }

  static int _turnRank(TurnKind k) => switch (k) {
    TurnKind.straight => 0,
    TurnKind.near => 1,
    TurnKind.far => 2,
    TurnKind.uTurn => 3,
  };

  /// Whether a car on [a] gives way to one on [b] (both free to go).
  static bool _yields(TrafficPath a, TrafficPath b, TrafficJunction j, DrivingSide side) {
    final aa = a.from!.endApproach!, ba = b.from!.endApproach!;
    if (j.control == JunctionControl.stop || j.control == JunctionControl.giveWay) {
      if (aa.minor != ba.minor) return aa.minor;
      if (aa.rank != ba.rank) return aa.rank < ba.rank;
    }
    if (identical(aa, ba)) return a.from!.laneIndex > b.from!.laneIndex;
    final ta = _turnRank(a.turn), tb = _turnRank(b.turn);
    if (ta != tb) return ta > tb;
    // The same turn: give way to the hand opposite the driving side.
    final hIn = Vector3(-aa.direction.x, 0, -aa.direction.z);
    final across = hIn.x * ba.direction.z - hIn.z * ba.direction.x; // < 0: b's road on a's right
    if (across.abs() > 0.3) {
      final fromRight = across < 0;
      return side == DrivingSide.right ? fromRight : !fromRight;
    }
    return aa.index > ba.index;
  }
}

/// A list compared by its elements.
final class _ListKey {
  _ListKey(this.items);

  final List<Object?> items;

  @override
  bool operator ==(Object other) {
    if (other is! _ListKey || other.items.length != items.length) return false;
    for (var i = 0; i < items.length; i++) {
      if (items[i] != other.items[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(items);
}
