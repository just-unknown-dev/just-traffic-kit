import 'dart:math' as math;

import 'package:just_game_engine/just_game_engine.dart';

import 'traffic_network.dart';
import 'traffic_path.dart';

/// A way through the roads: the lanes and turns to drive, one after
/// another.
final class TrafficRoute {
  TrafficRoute._(this.paths, this.from, this.to, this.seconds);

  /// The lanes and the connections between them, in order.
  final List<TrafficPath> paths;

  /// How far along the first it begins, and how far along the last it ends.
  final double from, to;

  /// How long it takes at the speed limits.
  final double seconds;

  /// How long it is, in metres.
  double get length {
    var sum = 0.0;
    for (var i = 0; i < paths.length; i++) {
      final (a, b) = _part(i);
      sum += b - a;
    }
    return sum;
  }

  /// It as points along it, each a place of its own, in the world's
  /// coordinates.
  List<Vector3> points() {
    final out = <Vector3>[];
    void add(Vector3 p) {
      if (out.isNotEmpty && (p - out.last).lengthSquared < 0.01) return;
      out.add(Vector3.copy(p));
    }

    final p = Vector3.zero();
    for (var i = 0; i < paths.length; i++) {
      final path = paths[i];
      final (a, b) = _part(i);
      add(path.positionAt(a, p));
      for (var k = 0; k < path.pointCount; k++) {
        final at = path.distanceAt(k);
        if (at > a && at < b) add(path.pointInto(k, p));
      }
      add(path.positionAt(b, p));
    }
    return out;
  }

  /// The part of [paths] at [i] that is driven.
  (double, double) _part(int i) {
    final path = paths[i];
    final a = i == 0 ? from : 0.0;
    final b = i == paths.length - 1 ? to : path.length;
    return (a, math.max(a, b));
  }
}

/// Finds ways through a [TrafficNetwork].
extension TrafficRouting on TrafficNetwork {
  /// The quickest way to drive from [from] to [to], both places within
  /// [reach] metres of a road; null when there is none.
  ///
  /// It keeps to the driving side and to the turns each lane has. A car
  /// that is [going] somewhere (a direction) sets off that way, and turns
  /// round only when the other way is much quicker.
  TrafficRoute? route(Vector3 from, Vector3 to, {Vector3? going, double reach = 120}) {
    final start = _nearest(from, reach), goal = _nearest(to, reach);
    if (start == null || goal == null) return null;
    var fastest = 1.0;
    for (final p in paths) {
      fastest = math.max(fastest, p.speedLimit);
    }

    // A side of a road (its lanes one way) is one place to be: cars change
    // lanes along it. Known by its innermost lane.
    final goals = <TrafficPath, double>{};
    for (final (lane, at) in _sides(goal)) {
      goals[_side(lane)] = lane.roadDistanceAt(at);
    }
    final end = Vector3.zero();
    goal.path.positionAt(goal.distance, end);

    final best = <TrafficPath, double>{};
    final cameBy = <TrafficPath, _Step>{};
    final open = _Heap();
    final p = Vector3.zero(), t = Vector3.zero();
    double ahead(TrafficPath path) {
      path.positionAt(path.length, p);
      final dx = p.x - end.x, dz = p.z - end.z;
      return math.sqrt(dx * dx + dz * dz) / fastest;
    }

    TrafficPath? found;
    var foundCost = double.infinity;
    TrafficPath? foundFrom;
    _Step? last;
    double startOf(TrafficPath lane) => lane.distanceAtRoad(start.path.roadDistanceAt(start.distance));

    // Off it goes, either way.
    for (final (lane, at) in _sides(start)) {
      final side = _side(lane);
      var cost = 0.0;
      if (going != null) {
        lane.tangentAt(at, t);
        // To turn round takes a while.
        if (t.x * going.x + t.z * going.z < 0) cost += 25;
      }
      final goalAt = goals[side];
      if (goalAt != null) {
        final there = lane.distanceAtRoad(goalAt);
        if (there >= at) {
          final all = cost + (there - at) / lane.speedLimit;
          if (all < foundCost) {
            foundCost = all;
            found = side;
            foundFrom = lane;
          }
        }
      }
      cost += (lane.length - at) / lane.speedLimit;
      if (cost < (best[side] ?? double.infinity)) {
        best[side] = cost;
        cameBy[side] = _Step(null, null);
        open.push(side, cost + ahead(lane));
      }
    }
    // Straight there along the road it is on.
    var direct = found != null;

    // [best] is the time to a side's end.
    final done = <TrafficPath>{};
    while (open.isNotEmpty) {
      final (side, bound) = open.pop();
      if (bound >= foundCost) break;
      if (!done.add(side)) continue;
      final cost = best[side]!;
      for (final lane in _lanes(side)) {
        for (final turn in lane.next) {
          final into = turn.to ?? turn.next.firstOrNull;
          if (into == null || into.kind != TrafficPathKind.lane) continue;
          final next = _side(into);
          final through = cost + turn.length / turn.speedLimit + (turn.turn == TurnKind.uTurn ? 15 : 0);
          final goalAt = goals[next];
          if (goalAt != null) {
            final all = through + into.distanceAtRoad(goalAt) / into.speedLimit;
            if (all < foundCost) {
              foundCost = all;
              found = next;
              foundFrom = into;
              direct = false;
              last = _Step(side, turn);
            }
          }
          if (done.contains(next)) continue;
          final to = through + into.length / into.speedLimit;
          if (to < (best[next] ?? double.infinity)) {
            best[next] = to;
            cameBy[next] = _Step(side, turn);
            open.push(next, to + ahead(into));
          }
        }
      }
    }
    if (found == null) return null;
    final endAt = foundFrom!.distanceAtRoad(goals[found]!);
    if (direct) return TrafficRoute._([foundFrom], startOf(foundFrom), endAt, foundCost);

    // Back from the end to the start: each turn, and the lane it leaves.
    final back = <TrafficPath>[foundFrom];
    var step = last;
    while (step != null && step.side != null) {
      final turn = step.turn!;
      back
        ..add(turn)
        ..add(turn.from ?? turn.previous.first);
      step = cameBy[step.side!];
    }
    final way = back.reversed.toList();
    return TrafficRoute._(way, startOf(way.first), endAt, foundCost);
  }

  ({TrafficPath path, double distance, double side})? _nearest(Vector3 at, double reach) {
    for (var r = 8.0; ; r = math.min(reach, r * 3)) {
      final found = nearestLane(at, maxSide: r);
      if (found != null || r >= reach) return found;
    }
  }

  /// The lane of [at] and the nearest one the other way, with how far along
  /// each the place is.
  static Iterable<(TrafficPath, double)> _sides(({TrafficPath path, double distance, double side}) at) sync* {
    yield (at.path, at.distance);
    final road = at.path.road;
    final other = at.path.forward ? road?.backwardLanes : road?.forwardLanes;
    if (other == null || other.isEmpty) return;
    yield (other.last, at.path.mapTo(other.last, at.distance));
  }

  static List<TrafficPath> _lanes(TrafficPath lane) {
    final road = lane.road;
    if (road == null) return [lane];
    return lane.forward ? road.forwardLanes : road.backwardLanes;
  }

  static TrafficPath _side(TrafficPath lane) => _lanes(lane).firstOrNull ?? lane;
}

/// How a side of a road was come to: from which, by which turn.
final class _Step {
  _Step(this.side, this.turn);

  final TrafficPath? side;
  final TrafficPath? turn;
}

/// The cheapest first.
final class _Heap {
  final List<(TrafficPath, double)> _all = [];

  bool get isNotEmpty => _all.isNotEmpty;

  void push(TrafficPath path, double cost) {
    _all.add((path, cost));
    var i = _all.length - 1;
    while (i > 0) {
      final up = (i - 1) >> 1;
      if (_all[up].$2 <= _all[i].$2) break;
      final t = _all[up];
      _all[up] = _all[i];
      _all[i] = t;
      i = up;
    }
  }

  (TrafficPath, double) pop() {
    final first = _all.first;
    final last = _all.removeLast();
    if (_all.isEmpty) return first;
    _all[0] = last;
    var i = 0;
    while (true) {
      final l = i * 2 + 1, r = l + 1;
      var least = i;
      if (l < _all.length && _all[l].$2 < _all[least].$2) least = l;
      if (r < _all.length && _all[r].$2 < _all[least].$2) least = r;
      if (least == i) return first;
      final t = _all[least];
      _all[least] = _all[i];
      _all[i] = t;
      i = least;
    }
  }
}
