import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

import '../network/traffic_agent.dart';
import 'traffic_sim.dart';

/// How much traffic a platform carries: more cars, further out, more of
/// them on physics on a desktop than on a phone.
final class TrafficQuality {
  /// A quality.
  const TrafficQuality({
    this.maxCars = 80,
    this.spawnRadius = 190,
    this.physicsRadius = 70,
    this.maxPhysicsCars = 18,
  });

  /// A phone's: 32 cars within 130 m, 8 of them on physics within 50 m.
  static const TrafficQuality phone = TrafficQuality(maxCars: 32, spawnRadius: 130, physicsRadius: 50, maxPhysicsCars: 8);

  /// A desktop's: 80 cars within 190 m, 18 on physics within 70 m.
  static const TrafficQuality desktop = TrafficQuality();

  /// The most cars at once.
  final int maxCars;

  /// How far round the player cars live, metres.
  final double spawnRadius;

  /// How near the player cars drive on physics, metres.
  final double physicsRadius;

  /// The most cars on physics at once (the nearest).
  final int maxPhysicsCars;
}

/// Something traffic must not hit — the player's car, a parked van, a
/// broken-down bus: each step it is put on every lane and turn it stands
/// in, and cars brake for it, wait, honk and go round it.
class TrafficObstacle3DComponent extends Component {
  /// An obstacle [halfLength] long and [halfWidth] wide each way from its
  /// middle (a car's by default).
  TrafficObstacle3DComponent({this.halfLength = 2.3, this.halfWidth = 1.0, this.stuck = false, this.enabled = true});

  /// Half its length and width, metres.
  double halfLength, halfWidth;

  /// Whether it stays put for good (a wreck, a parked car): cars go round it
  /// rather than wait.
  bool stuck;

  /// Whether traffic sees it.
  bool enabled;

  /// Where it is on the roads now: one agent for each path it stands in.
  /// Runtime only.
  final List<TrafficAgent> agents = [];
}

/// A traffic car: the traffic system adds it to each car it spawns.
class TrafficCar3DComponent extends Component {
  /// The car [car], made from [prefab].
  TrafficCar3DComponent(this.car, this.prefab);

  /// Its driver and place on the roads.
  final TrafficCar car;

  /// The prefab it was made from.
  final String prefab;

  /// Its body and collider while it is on rails (taken off it then, put back
  /// for physics).
  RigidBody3DComponent? body;

  /// See [body].
  Collider3DComponent? collider;

  /// Its wheels: their entities, which wheel each is (0 front left .. 3 rear
  /// right), and where each sits on the car at rest.
  final List<({Entity entity, int wheel, Vector3 rest})> wheels = [];

  /// How far its wheels have turned, radians; their radius, metres; and the
  /// distance between its axles.
  double wheelSpin = 0, wheelRadius = 0.35, wheelbase = 2.6;

  /// How hard its front wheels may steer, radians.
  double maxSteer = 0.55;

  /// Where its front and rear wheels' centres hang at rest (y, its own
  /// space before scale is not applied: metres), and how far its origin sits
  /// from the road then (+Y down).
  double frontHang = -0.35, rearHang = -0.35, restLift = 0;

  /// Whether it has crashed off its lane: it stops, stays on physics, and
  /// goes once out of sight.
  bool wrecked = false;

  /// Seconds since it crashed.
  double wreckedFor = 0;

  /// Its obstacle on the roads while wrecked.
  final List<TrafficAgent> wreckAgents = [];

  /// Whether its head and tail lights are on (the level's lights), and
  /// whether its brake lights show. Runtime only: the traffic system sets
  /// them each step.
  bool lightsOn = false, braking = false;

  /// Its body's box (size and middle, its own space): where its lights go.
  /// Set when it is made.
  final Vector3 lightBox = Vector3(1.8, 1.2, 4.4), lightBoxAt = Vector3(0, -0.8, 0);
}

/// A traffic car honked.
final class TrafficHornEvent extends GameEvent {
  /// [car] honked at [position].
  TrafficHornEvent(this.car, this.position);

  /// The car's entity.
  final Entity car;

  /// Where it was.
  final Vector3 position;
}
