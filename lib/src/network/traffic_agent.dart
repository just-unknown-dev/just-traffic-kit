import 'package:just_game_engine/just_game_engine.dart';

import 'traffic_path.dart';

/// Someone on the roads the traffic sees: a traffic car, or something it
/// must not hit (the player's car, a wreck, a person on the road), placed
/// on a path by how far along it is.
final class TrafficAgent {
  /// An agent [halfLength] long each way from its middle.
  TrafficAgent({this.entity, required this.halfLength, this.halfWidth = 1, this.obstacle = false});

  /// Its entity, when it has one.
  final Entity? entity;

  /// The path it is on, or null while off the roads.
  TrafficPath? path;

  /// How far along [path] its middle is, metres.
  double s = 0;

  /// Its speed along [path], m/s (negative going the other way).
  double v = 0;

  /// Half its length and width, metres.
  double halfLength, halfWidth;

  /// Whether it is not traffic: it moves (or stands) as it likes, and
  /// traffic keeps clear of it.
  final bool obstacle;

  /// Whether it has stopped for good where it is (a wreck, a parked car):
  /// cars behind it go round when they can.
  bool stuck = false;

  /// Whether it stands in a queue (waiting behind someone, or at a line):
  /// a car behind it waits too, rather than going round.
  bool queued = false;

  /// For traffic: the connection it means to take next.
  TrafficPath? planned;

  /// For traffic: whether it may enter [planned] now (lights, signs, room).
  bool mayEnter = false;

  /// For traffic at an all-way stop: when it stopped at the line, seconds.
  double stoppedAt = -1;

  @override
  String toString() => 'agent(${entity?.name ?? (obstacle ? 'obstacle' : 'car')} on $path at ${s.toStringAsFixed(1)})';
}
