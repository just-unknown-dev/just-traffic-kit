import 'dart:math' as math;

import 'package:just_game_engine/just_game_engine.dart';

import '../network/traffic_agent.dart';
import '../network/traffic_network.dart';
import '../network/traffic_path.dart';
import '../network/traffic_signals.dart';
import '../roads/traffic_components.dart';

/// How a traffic car is driven.
enum TrafficDriveMode {
  /// Gliding along its lane, placed by the traffic itself: far from the
  /// player, no physics.
  rails,

  /// A physics vehicle the traffic steers, throttles and brakes: near the
  /// player. Its place on its lane is read back from its body.
  physics,
}

/// A driver's temper: how fast, how close, how polite.
final class TrafficDriverStyle {
  /// A style.
  const TrafficDriverStyle({
    this.speedFactor = 1,
    this.maxAccel = 1.8,
    this.comfortBrake = 2.8,
    this.headway = 1.4,
    this.minGap = 2.2,
    this.politeness = 0.3,
  });

  /// A random style round the usual from [random].
  factory TrafficDriverStyle.random(math.Random random) => TrafficDriverStyle(
    speedFactor: 0.88 + random.nextDouble() * 0.22,
    maxAccel: 1.4 + random.nextDouble() * 1.0,
    comfortBrake: 2.4 + random.nextDouble() * 0.8,
    headway: 1.1 + random.nextDouble() * 0.7,
    minGap: 1.8 + random.nextDouble() * 1.0,
    politeness: 0.1 + random.nextDouble() * 0.5,
  );

  /// Its cruising speed as a share of the limit.
  final double speedFactor;

  /// How hard it speeds up and likes to brake, m/s².
  final double maxAccel, comfortBrake;

  /// The time gap it keeps to the car ahead (s), and the gap it stops at (m).
  final double headway, minGap;

  /// How much it weighs others' slowing when changing lanes (0..1).
  final double politeness;
}

/// A traffic car on the roads: where it is on its path, how it means to go
/// on, and what it is doing (changing lanes, going round, waiting).
final class TrafficCar {
  /// A car [halfLength] long each way, driven in [style].
  TrafficCar({this.entity, required double halfLength, double halfWidth = 1, this.style = const TrafficDriverStyle(), this.id = 0})
    : agent = TrafficAgent(entity: entity, halfLength: halfLength, halfWidth: halfWidth);

  /// Its entity.
  final Entity? entity;

  /// Its place on the roads.
  final TrafficAgent agent;

  /// How it drives.
  final TrafficDriverStyle style;

  /// Its number, staggering its thinking from others'.
  final int id;

  /// Rails or physics.
  TrafficDriveMode mode = TrafficDriveMode.rails;

  /// The acceleration it wants now (m/s²): what rails apply and physics
  /// steers its throttle and brake by.
  double accel = 0;

  /// How far it sits to the right of its path's middle (m), easing to
  /// [lateralTarget] (0 but while going round something).
  double lateral = 0, lateralTarget = 0, _lateralSpeed = 0;

  /// The furthest along its path it may go this step (a line or a car it
  /// stops for); infinite when nothing stops it.
  double stopAt = double.infinity;

  /// The agent it is going round, while it does.
  TrafficAgent? passing;

  /// Seconds it has been stopped behind something that is not queueing,
  /// and until it may honk again.
  double blockedFor = 0, hornIn = 0;

  /// Whether it came to a halt at its stop line (signs).
  bool stoppedAtLine = false;

  /// Whether it reached a lane's end with nowhere to go.
  bool finished = false;

  /// The hardest it braked this step (m/s², positive).
  double braking = 0;

  double _thinkIn = 0;
  // In the oncoming lane while going round something.
  final TrafficAgent _ghost = TrafficAgent(halfLength: 2.3, obstacle: true);
  // Still in the lane it is changing out of.
  final TrafficAgent _leaving = TrafficAgent(halfLength: 2.3);
  TrafficPath? _leavingLane;

  /// Its path, and how far along.
  TrafficPath? get path => agent.path;

  /// See [path].
  double get s => agent.s;

  /// Its speed, m/s.
  double get speed => agent.v;

  @override
  String toString() => 'car$id(${mode.name}, $agent, ${speed.toStringAsFixed(1)} m/s)';
}

/// The traffic's rules and driving, without entities: lights change, cars
/// on rails move, every car decides how hard to speed up or brake (the
/// intelligent driver model), which way to turn, when to change lanes
/// (MOBIL), when to give way and when to go round something stuck.
final class TrafficSim {
  /// Traffic on [network].
  TrafficSim(this.network, {math.Random? random}) : random = random ?? math.Random(1);

  /// The roads.
  TrafficNetwork network;

  /// Its choices.
  final math.Random random;

  /// The cars.
  final List<TrafficCar> cars = [];

  /// What traffic keeps clear of (placed on paths by whoever owns them).
  final List<TrafficAgent> obstacles = [];

  /// Seconds run.
  double time = 0;

  /// Heard when a car honks.
  void Function(TrafficCar car)? onHorn;

  /// Puts [car] on [path] at [s], going [speed].
  void place(TrafficCar car, TrafficPath path, double s, double speed) {
    final a = car.agent
      ..path = path
      ..s = s
      ..v = speed
      ..planned = null
      ..mayEnter = false
      ..stoppedAt = -1;
    a.queued = false;
    car
      ..lateral = 0
      ..lateralTarget = 0
      .._lateralSpeed = 0
      ..passing = null
      ..stoppedAtLine = false
      ..finished = false
      .._thinkIn = random.nextDouble();
    if (path.kind == TrafficPathKind.lane) _plan(car);
    if (!cars.contains(car)) cars.add(car);
  }

  /// Takes [car] off the roads.
  void remove(TrafficCar car) {
    cars.remove(car);
    car.agent.path = null;
    for (final j in network.junctions) {
      j.waiting.remove(car.agent);
    }
  }

  /// One step of [dt] seconds.
  void step(double dt) {
    time += dt;
    for (final j in network.junctions) {
      j.signals?.advance(dt);
    }
    _occupy();
    for (final car in cars) {
      if (car.agent.path == null) continue;
      _decide(car, dt);
    }
    for (final car in cars) {
      if (car.agent.path == null) continue;
      _ease(car, dt);
      if (car.mode == TrafficDriveMode.rails) _move(car, dt);
    }
  }

  /// Every path's agents, sorted.
  void _occupy() {
    for (final p in network.paths) {
      p.agents.clear();
    }
    for (final car in cars) {
      final p = car.agent.path;
      if (p != null) p.agents.add(car.agent);
      // Going round, it is in the oncoming lane too.
      final passing = car.passing;
      final onc = p?.oncoming;
      if (passing != null && onc != null) {
        car._ghost
          ..path = onc
          ..s = p!.mapTo(onc, car.agent.s)
          ..v = -car.agent.v
          ..halfLength = car.agent.halfLength;
        onc.agents.add(car._ghost);
      }
      // Changing lanes, it is in both until it is mostly across.
      final leaving = car._leavingLane;
      if (leaving != null && p != null) {
        if ((car.lateral - car.lateralTarget).abs() < 1.2 || p.kind != TrafficPathKind.lane) {
          car._leavingLane = null;
        } else {
          car._leaving
            ..path = leaving
            ..s = p.mapTo(leaving, car.agent.s)
            ..v = car.agent.v
            ..halfLength = car.agent.halfLength
            ..halfWidth = car.agent.halfWidth;
          leaving.agents.add(car._leaving);
        }
      }
    }
    for (final o in obstacles) {
      o.path?.agents.add(o);
    }
    for (final p in network.paths) {
      if (p.agents.length > 1) p.sortAgents();
    }
  }

  /// The car's next turn: among every turn its approach offers, weighted
  /// to go straight; a turn from another lane makes it change lanes.
  void _plan(TrafficCar car) {
    final lane = car.agent.path!;
    final a = lane.endApproach;
    if (a == null) {
      car.agent.planned = lane.next.isEmpty ? null : lane.next.first;
      return;
    }
    final options = <TrafficPath>[for (final l in a.incoming) ...l.next];
    if (options.isEmpty) {
      car.agent.planned = null;
      return;
    }
    double weight(TrafficPath c) => switch (c.turn) {
      TurnKind.straight => 0.55,
      TurnKind.near => 0.25,
      TurnKind.far => 0.2,
      TurnKind.uTurn => 0.05,
    };
    // A turn from its own lane a little likelier: fewer lane changes.
    double w(TrafficPath c) => weight(c) * (identical(c.from, lane) ? 1.6 : 1.0);
    final total = options.fold(0.0, (s, c) => s + w(c));
    var pick = random.nextDouble() * total;
    for (final c in options) {
      pick -= w(c);
      if (pick <= 0) {
        car.agent.planned = c;
        return;
      }
    }
    car.agent.planned = options.last;
  }

  /// The intelligent driver model: how hard to speed up at [v] towards
  /// [v0], [gap] behind something going [dv] slower.
  static double idm(TrafficDriverStyle st, double v, double v0, double gap, double dv) {
    final a = st.maxAccel, b = st.comfortBrake;
    final free = 1 - math.pow(v / math.max(v0, 0.1), 4).toDouble();
    if (gap == double.infinity) return a * free;
    final sStar = st.minGap + math.max(0, v * st.headway + v * dv / (2 * math.sqrt(a * b)));
    final g = math.max(gap, 0.05);
    return a * (free - (sStar / g) * (sStar / g));
  }

  /// The way on from [path] for [car]: its planned turn off a lane, or a
  /// connection's lane.
  TrafficPath? _nextOf(TrafficCar car, TrafficPath path) {
    if (path.kind == TrafficPathKind.connection) return path.next.isEmpty ? null : path.next.first;
    if (identical(path, car.agent.path)) return car.agent.planned;
    // A lane further on: its straightest turn, as a guess.
    for (final c in path.next) {
      if (c.turn == TurnKind.straight) return c;
    }
    return path.next.isEmpty ? null : path.next.first;
  }

  /// The nearest agent ahead of [car] within [reach] along its way: the gap
  /// to it and its speed; skipping [car.passing].
  ({double gap, double v, TrafficAgent? agent}) _leader(TrafficCar car, double reach, {TrafficPath? onPath, double? at}) {
    final me = car.agent;
    var path = onPath ?? me.path!;
    var s = at ?? me.s;
    var ahead = 0.0;
    for (var hop = 0; hop < 6 && path.length > 0; hop++) {
      TrafficAgent? best;
      var bestS = double.infinity;
      for (final o in path.agents) {
        if (identical(o, me) || identical(o, car.passing) || identical(o, car._ghost) || identical(o, car._leaving)) continue;
        if (hop == 0 && o.s <= s) continue;
        if (o.s < bestS) {
          bestS = o.s;
          best = o;
        }
      }
      // Leaving a lane, cars just into its other turns are still ahead.
      if (path.kind == TrafficPathKind.lane && path.length - s < reach) {
        for (final c in path.next) {
          if (identical(c, _nextOf(car, path))) continue;
          for (final o in c.agents) {
            if (o.s > o.halfLength + 4) continue;
            final d = path.length - s + o.s;
            if (d < (best == null ? double.infinity : bestS - s)) {
              best = o;
              bestS = s + d;
            }
          }
        }
      }
      if (best != null) {
        final gap = ahead + (bestS - s) - me.halfLength - best.halfLength;
        return (gap: gap, v: best.v, agent: best);
      }
      ahead += path.length - s;
      if (ahead > reach) break;
      final next = _nextOf(car, path);
      if (next == null) break;
      path = next;
      s = 0;
    }
    return (gap: double.infinity, v: 0, agent: null);
  }

  /// The speed it should be at for the bends ahead within braking reach.
  double _bendSpeed(TrafficCar car, double v0) {
    final st = car.style;
    final v = car.agent.v;
    final reach = v * v / (2 * st.comfortBrake) + 20;
    var path = car.agent.path!;
    var s = car.agent.s;
    var ahead = 0.0;
    var allowed = v0;
    for (var hop = 0; hop < 4; hop++) {
      final to = math.min(path.length, s + reach - ahead);
      // Sample the bends every few metres.
      for (var x = s; x <= to; x += 3) {
        final vc = path.curveSpeedAt(x) * st.speedFactor;
        final d = ahead + (x - s);
        allowed = math.min(allowed, math.sqrt(vc * vc + 2 * st.comfortBrake * d));
      }
      ahead += path.length - s;
      if (ahead >= reach) break;
      final next = _nextOf(car, path);
      if (next == null) break;
      path = next;
      s = 0;
      allowed = math.min(allowed, math.sqrt(math.pow(next.speedLimit * st.speedFactor, 2) + 2 * st.comfortBrake * ahead));
    }
    return allowed;
  }

  void _decide(TrafficCar car, double dt) {
    final me = car.agent;
    final path = me.path!;
    final st = car.style;
    final v = me.v;
    final v0 = _bendSpeed(car, path.speedLimit * st.speedFactor);
    var a = idm(st, v, v0, double.infinity, 0);
    car.stopAt = double.infinity;
    final reach = math.max(60.0, v * 5);
    final lead = _leader(car, reach);
    if (lead.agent != null) a = math.min(a, idm(st, v, v0, lead.gap, v - lead.v));
    // Stops: lights, signs, giving way, a full box.
    final stop = _stopFor(car);
    if (stop != null) {
      // Drawn up to the line: the gap it keeps to a car is not kept to a
      // line, so it stops half a metre short.
      final gap = stop - me.s - me.halfLength - 0.5 + st.minGap;
      a = math.min(a, idm(st, v, v0, math.max(gap, 0.05), v));
      car.stopAt = math.max(me.s, stop - me.halfLength - 0.3);
    }
    // Queued behind someone, or waiting at a line.
    me.queued = v < 1.5 && ((lead.agent != null && lead.gap < 8 && (lead.agent!.queued || lead.agent!.v < 1.5) && !lead.agent!.stuck && !lead.agent!.obstacle) || (stop != null && stop - me.s < 12));
    // Stuck behind something that will not move: wait, honk, go round.
    final blocker = lead.agent;
    final blocked = blocker != null && lead.gap < 10 && v < 0.5 && (blocker.stuck || (blocker.obstacle && blocker.v.abs() < 0.3));
    car.blockedFor = blocked ? car.blockedFor + dt : 0;
    car.hornIn = math.max(0, car.hornIn - dt);
    if (car.blockedFor > 2.5 && car.hornIn == 0) {
      car.hornIn = 7 + random.nextDouble() * 6;
      onHorn?.call(car);
    }
    if (blocked && car.blockedFor > 4 && car.passing == null) _tryPass(car, blocker, lead.gap);
    final passing = car.passing;
    if (passing != null && (passing.path != path || me.s > passing.s + passing.halfLength + me.halfLength + 3 || passing.path == null)) {
      car.passing = null;
      car.lateralTarget = 0;
    }
    final clamped = a.clamp(-9.0, st.maxAccel);
    car.braking = math.max(0, -clamped);
    // Braked hard for something not traffic: honk.
    if (clamped < -5 && blocker != null && blocker.obstacle && car.hornIn == 0) {
      car.hornIn = 5 + random.nextDouble() * 5;
      onHorn?.call(car);
    }
    car.accel = clamped;
    car._thinkIn -= dt;
    if (car._thinkIn <= 0 && path.kind == TrafficPathKind.lane) {
      car._thinkIn = 0.6 + random.nextDouble() * 0.4;
      _changeLanes(car, a);
    }
  }

  /// How far along its path it must stop for its next turn now, or null.
  double? _stopFor(TrafficCar car) {
    final me = car.agent;
    final path = me.path!;
    if (path.kind == TrafficPathKind.connection) return _yieldInBox(car, path);
    final a = path.endApproach;
    final c = me.planned;
    if (a == null || c == null) {
      if (c == null) return path.length;
      return null;
    }
    final j = a.junction;
    final line = path.stopLine;
    final front = me.s + me.halfLength;
    // Committed: over the line.
    if (front > line + 0.5) {
      me.mayEnter = true;
      return null;
    }
    // Too far off to matter yet.
    if (line - front > math.max(45, me.v * me.v / 3 + 15)) {
      me.mayEnter = false;
      return null;
    }
    var go = true;
    switch (j.signalFor(a, turn: c.turn)) {
      case SignalState.red:
        go = false;
      case SignalState.amber:
        // Stop if it comfortably can.
        if (line - front > me.v * me.v / (2 * 3.5) + 1) go = false;
      case SignalState.green:
    }
    if (go && j.mustStop(a)) {
      if (!car.stoppedAtLine) {
        if (me.v < 0.3 && line - front < 2.0) {
          car.stoppedAtLine = true;
          me.stoppedAt = time;
          if (j.control == JunctionControl.allWayStop && !j.waiting.contains(me)) j.waiting.add(me);
        } else {
          go = false;
        }
      }
      if (go && j.control == JunctionControl.allWayStop && !_myTurn(car, j, c)) go = false;
    }
    if (go && !_gapFor(car, c, line - front)) go = false;
    if (go && !_roomOn(car, c)) go = false;
    me.mayEnter = go;
    if (go && j.control == JunctionControl.allWayStop) j.waiting.remove(me);
    return go ? null : line;
  }

  /// At an all-way stop: whether no one who stopped first is waiting to
  /// cross its way, and no one is crossing it now.
  bool _myTurn(TrafficCar car, TrafficJunction j, TrafficPath c) {
    for (final other in j.waiting) {
      if (identical(other, car.agent)) break;
      final oc = other.planned;
      if (oc == null || other.path == null) continue;
      if (c.conflicts.any((k) => identical(k.other, oc))) return false;
    }
    for (final k in c.conflicts) {
      for (final o in k.other.agents) {
        if (o.s < k.otherAt + o.halfLength + 1.5) return false;
      }
      if (_entering(k.other)) return false;
    }
    return true;
  }

  /// Whether a car has been let into [c] but is still on its lane in.
  bool _entering(TrafficPath c) {
    final from = c.from;
    if (from == null) return false;
    for (final o in from.agents) {
      if (identical(o.planned, c) && o.mayEnter && from.stopLine - (o.s + o.halfLength) < 6) return true;
    }
    return false;
  }

  /// Whether the way across [c] is clear for [car], [toLine] metres short
  /// of its stop line: no one it gives way to gets to a crossing point
  /// before it has cleared it, and no one is standing in one.
  bool _gapFor(TrafficCar car, TrafficPath c, double toLine) {
    final me = car.agent;
    final st = car.style;
    for (final k in c.conflicts) {
      // When it gets to the crossing point, and when it is through it, at
      // the speed the turn lets it take.
      final d = math.max(0.0, toLine) + k.at;
      final turnV = c.slowestBetween(0, k.at) * st.speedFactor;
      final v = math.min(me.v, turnV);
      final reachT = v > 2 ? d / v : math.sqrt(2 * d / st.maxAccel) + 0.5;
      final clearT = reachT + (me.halfLength * 2 + 3) / math.max(math.min(turnV, math.max(me.v, 3)), 2);
      final y = k.other;
      for (final o in y.agents) {
        final dz = k.otherAt - o.s;
        if (dz < -(o.halfLength + me.halfWidth + 1)) continue; // gone by
        if (dz.abs() < o.halfLength + me.halfWidth + 1) return false; // standing in it
        final tz = o.v > 0.5 ? dz / o.v : double.infinity;
        // Someone already in the junction goes first, whoever has the way.
        if (tz < clearT + 1 && (k.yields || dz < 10)) return false;
      }
      // Someone let in and about to cross the line goes first too.
      if (!k.yields) {
        if (_entering(y) && k.merge) return false;
        continue;
      }
      // Coming up to it on its lane, free to go.
      final from = y.from;
      if (from == null) continue;
      for (final o in from.agents) {
        if (!identical(o.planned, y) || !o.mayEnter) continue;
        final dz = (from.length - o.s) + k.otherAt;
        final tz = o.v > 0.5 ? dz / o.v : math.sqrt(2 * dz / 2.0) + 0.5;
        if (tz < clearT + 1) return false;
      }
    }
    return true;
  }

  /// Whether the lane [c] leads to has room for [car] past the junction.
  bool _roomOn(TrafficCar car, TrafficPath c) {
    final out = c.to;
    if (out == null) return true;
    final me = car.agent;
    for (final o in out.agents) {
      if (o.s - o.halfLength < me.halfLength * 2 + 3 && o.v < 2) return false;
    }
    // Others already in the box heading there take room too.
    var queued = 0.0;
    for (final other in out.previous) {
      for (final o in other.agents) {
        if (!identical(o, me) && o.v < 1) queued += o.halfLength * 2 + 2;
      }
    }
    if (queued == 0) return true;
    TrafficAgent? last;
    for (final o in out.agents) {
      last ??= o;
    }
    return last == null || last.s - last.halfLength > queued + me.halfLength * 2 + 3;
  }

  /// In a junction: where to stop short of a crossing point someone is
  /// standing in or will get to first, or null.
  double? _yieldInBox(TrafficCar car, TrafficPath c) {
    final me = car.agent;
    double? stop;
    for (final k in c.conflicts) {
      if (k.at < me.s - me.halfLength - k.other.width / 2) continue; // passed it
      final y = k.other;
      for (final o in y.agents) {
        final dz = k.otherAt - o.s;
        final reach = o.halfLength + me.halfWidth + 0.8;
        if (dz < -reach) continue; // it has gone by
        final standing = dz.abs() < reach;
        var clash = false;
        if (!standing && k.yields) {
          // Whether the two would be in the crossing point at once.
          final mine = me.halfLength + o.halfWidth + 0.8;
          final dx = k.at - me.s;
          final vx = math.max(me.v, 0.5), vz = o.v;
          final tIn = math.max(0.0, dx - mine) / vx, tOut = (dx + mine) / vx;
          if (vz > 0.3) {
            final zIn = math.max(0.0, dz - reach) / vz, zOut = (dz + reach) / vz;
            clash = tIn < zOut + 0.6 && zIn < tOut + 0.6;
          }
        }
        if (standing || clash) {
          final at = k.at - me.halfLength - o.halfWidth - 1;
          if (at > me.s - 0.5) stop = math.min(stop ?? double.infinity, at + me.halfLength);
        }
      }
    }
    return stop;
  }

  /// Changes lanes when it must (for its turn) or gains by it (MOBIL).
  void _changeLanes(TrafficCar car, double aHere) {
    final me = car.agent;
    final lane = me.path!;
    if (car.passing != null || car.lateral.abs() > 0.4) return;
    final planned = me.planned;
    final toLine = lane.stopLine - me.s;
    TrafficPath? must;
    if (planned != null && !identical(planned.from, lane) && planned.from != null) {
      final target = planned.from!;
      must = target.laneIndex > lane.laneIndex ? lane.outer : lane.inner;
      if (toLine < 12) {
        // Too late: take a turn from this lane instead.
        me.planned = lane.next.isEmpty ? null : lane.next[random.nextInt(lane.next.length)];
        must = null;
      }
    }
    final candidates = must != null ? [must] : [lane.outer, lane.inner];
    if (must == null && toLine < 30) return;
    for (final target in candidates) {
      if (target == null) continue;
      final at = lane.mapTo(target, me.s);
      if (at < 2 || at > target.length - 2) continue;
      // Someone moving across into or out of it nearby: wait.
      if (target.agents.any((o) => !identical(o, me) && (o.s - at).abs() < 14 && _crossing(o))) continue;
      // Its new leader, and its new follower's view of it.
      final lead = _leader(car, 60, onPath: target, at: at);
      final aThere = idm(car.style, me.v, target.speedLimit * car.style.speedFactor, lead.gap, me.v - (lead.agent?.v ?? 0));
      // Its new follower: on the lane, or still on a turn into it.
      TrafficAgent? follower;
      var followerS = double.negativeInfinity;
      for (final o in target.agents) {
        if (o.s < at && o.s > followerS) {
          follower = o;
          followerS = o.s;
        }
      }
      if (follower == null) {
        for (final prev in target.previous) {
          for (final o in prev.agents) {
            final behind = o.s - prev.length;
            if (behind > followerS) {
              follower = o;
              followerS = behind;
            }
          }
        }
      }
      var followerLoss = 0.0;
      if (follower != null) {
        final gap = at - followerS - follower.halfLength - me.halfLength;
        if (gap < 1.5) continue;
        final style = _styleOf(follower);
        final after = idm(style, follower.v, target.speedLimit, gap, follower.v - me.v);
        if (after < -4) continue; // unsafe
        followerLoss = math.max(0, -after);
      }
      if (lead.gap < 1.5) continue;
      final gain = aThere - aHere - car.style.politeness * followerLoss;
      // Keep to the outer lanes unless passing.
      final bias = identical(target, lane.outer) ? 0.1 : -0.1;
      if (must == null && gain + bias < 0.35) continue;
      _shiftLane(car, target, at);
      return;
    }
  }

  /// Whether [a] is a car part way across from one lane to another.
  bool _crossing(TrafficAgent a) {
    for (final c in cars) {
      if (identical(c.agent, a) || identical(c._leaving, a)) return c._leavingLane != null;
    }
    return false;
  }

  TrafficDriverStyle _styleOf(TrafficAgent a) {
    for (final c in cars) {
      if (identical(c.agent, a)) return c.style;
    }
    return const TrafficDriverStyle();
  }

  void _shiftLane(TrafficCar car, TrafficPath target, double at) {
    final me = car.agent;
    final from = me.path!;
    final here = from.positionAt(me.s, Vector3.zero());
    final there = target.positionAt(at, Vector3.zero());
    final t = target.tangentAt(at, Vector3.zero());
    // Right of the way it runs: (tz, 0, -tx) for up -Y.
    final side = (here.x - there.x) * t.z + (here.z - there.z) * -t.x;
    me
      ..path = target
      ..s = at;
    car.lateral = side + car.lateral;
    car._leavingLane = from;
    if (!identical(me.planned?.from, target)) {
      // Its turn from the new lane: the same one if it can, else plan again.
      final same = target.next.where((c) => identical(c.to, me.planned?.to)).toList();
      if (same.isNotEmpty) {
        me.planned = same.first;
      } else if (!target.next.contains(me.planned)) {
        _plan(car);
        if (!identical(me.planned?.from, target)) {
          me.planned = target.next.isEmpty ? null : target.next.first;
        }
      }
    }
  }

  /// Goes round [blocker] by the oncoming lane when it is clear far enough.
  void _tryPass(TrafficCar car, TrafficAgent blocker, double gap) {
    final me = car.agent;
    final lane = me.path!;
    final onc = lane.oncoming;
    if (onc == null || lane.kind != TrafficPathKind.lane) return;
    final passEnd = me.s + gap + me.halfLength * 2 + blocker.halfLength * 2 + 8;
    if (passEnd > lane.stopLine - 5) return; // not through a junction
    // The stretch of the oncoming lane it needs, and time to drive it.
    final a = lane.mapTo(onc, me.s - me.halfLength - 2);
    final b = lane.mapTo(onc, passEnd);
    final lo = math.min(a, b), hi = math.max(a, b);
    final needT = math.sqrt(2 * (passEnd - me.s) / car.style.maxAccel) + 1;
    for (final o in onc.agents) {
      if (o.s > lo - o.halfLength && o.s < hi + o.halfLength) return;
      // Coming towards it: oncoming cars run up their lane, towards lo.
      if (o.s < lo && o.v > 0 && (lo - o.s) / o.v < needT + 2) return;
    }
    final here = lane.positionAt(me.s, Vector3.zero());
    final there = onc.positionAt(lane.mapTo(onc, me.s), Vector3.zero());
    final t = lane.tangentAt(me.s, Vector3.zero());
    car
      ..passing = blocker
      ..lateralTarget = (there.x - here.x) * t.z + (there.z - here.z) * -t.x;
    car.blockedFor = 0;
  }

  /// Eases its sideways offset to its target, a smooth swerve.
  void _ease(TrafficCar car, double dt) {
    const k = 2.2;
    final c = 2 * math.sqrt(k);
    final err = car.lateral - car.lateralTarget;
    if (err.abs() < 1e-4 && car._lateralSpeed.abs() < 1e-4) {
      car.lateral = car.lateralTarget;
      car._lateralSpeed = 0;
      return;
    }
    car._lateralSpeed += (-k * err - c * car._lateralSpeed) * dt;
    car.lateral += car._lateralSpeed * dt;
  }

  /// Moves a car on rails: speed by its acceleration, along its path and on
  /// to the next, never past where it stops.
  void _move(TrafficCar car, double dt) {
    final me = car.agent;
    final v1 = math.max(0.0, me.v + car.accel * dt);
    var s = me.s + (me.v + v1) / 2 * dt;
    if (s > car.stopAt) {
      s = math.max(me.s, car.stopAt);
      me.v = 0;
    } else {
      me.v = v1;
    }
    me.s = s;
    advance(car);
  }

  /// Carries [car] on to the path after its own once past its end.
  void advance(TrafficCar car) {
    final me = car.agent;
    var guard = 0;
    while (me.path != null && me.s > me.path!.length && guard++ < 4) {
      final path = me.path!;
      final next = path.kind == TrafficPathKind.lane ? me.planned : (path.next.isEmpty ? null : path.next.first);
      if (next == null) {
        me.s = path.length;
        me.v = 0;
        car.finished = true;
        return;
      }
      me.s -= path.length;
      me.path = next;
      car.stoppedAtLine = false;
      me.stoppedAt = -1;
      if (next.kind == TrafficPathKind.lane) {
        me.planned = null;
        me.mayEnter = false;
        _plan(car);
      }
    }
    // Backed off the start (physics, reversing): back on the path before.
    while (me.path != null && me.s < 0 && me.path!.previous.isNotEmpty && guard++ < 4) {
      final prev = me.path!.previous.first;
      me.s += prev.length;
      if (prev.kind == TrafficPathKind.lane) {
        me.planned = me.path;
      }
      me.path = prev;
    }
  }

  /// Where [car] is now and which way it faces: its path's point plus its
  /// sideways offset, and the way between where its front and back wheels
  /// are on its path.
  void poseOf(TrafficCar car, Vector3 position, Vector3 forward, {double wheelbase = 2.6}) {
    final me = car.agent;
    final path = me.path!;
    final half = wheelbase / 2;
    final front = Vector3.zero(), back = Vector3.zero();
    _along(car, path, me.s + half, front);
    _along(car, path, me.s - half, back);
    forward
      ..setFrom(front)
      ..sub(back);
    final l = forward.length;
    if (l > 1e-6) {
      forward.scale(1 / l);
    } else {
      path.tangentAt(me.s, forward);
    }
    position
      ..setFrom(front)
      ..add(back)
      ..scale(0.5);
    if (car.lateral != 0) {
      // Right of the way it faces: (fz, 0, -fx) for up -Y.
      final r = Vector3(forward.z, 0, -forward.x)..normalize();
      position.addScaled(r, car.lateral);
    }
  }

  /// Where [car]'s way is [distance] ahead of it (behind, negative): along
  /// its path and on along its planned turn and the lanes after, into
  /// [out].
  void pointAhead(TrafficCar car, double distance, Vector3 out) {
    var path = car.agent.path!;
    var s = car.agent.s + distance;
    for (var hop = 0; hop < 4 && s > path.length; hop++) {
      final next = _nextOf(car, path);
      if (next == null) break;
      s -= path.length;
      path = next;
    }
    if (s < 0 && path.previous.isNotEmpty) {
      final prev = path.previous.first;
      prev.positionAt(prev.length + s, out);
      return;
    }
    path.positionAt(s, out);
  }

  /// [s] along [path], carried on to the next path or back to the one
  /// before past its ends.
  void _along(TrafficCar car, TrafficPath path, double s, Vector3 out) {
    if (s > path.length) {
      final next = path.kind == TrafficPathKind.lane ? car.agent.planned : (path.next.isEmpty ? null : path.next.first);
      if (identical(path, car.agent.path) && next != null) {
        next.positionAt(s - path.length, out);
        return;
      }
    } else if (s < 0 && path.previous.isNotEmpty) {
      final prev = path.previous.first;
      prev.positionAt(prev.length + s, out);
      return;
    }
    path.positionAt(s, out);
  }
}
