import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:just_game_engine/just_game_engine.dart';

import '../network/traffic_network.dart';
import '../network/traffic_path.dart' show TurnKind;
import '../render/road_mesh.dart';

/// Which side of the road traffic keeps to.
enum DrivingSide {
  /// Keep right (most of the world): a near turn is a right turn.
  right,

  /// Keep left (the UK, Japan, Australia...): a near turn is a left turn.
  left,
}

/// How a junction decides who goes.
enum JunctionControl {
  /// Picked from its roads: two roads meeting are a bend, roads of
  /// different [Road3DComponent.rank] give way to the higher, four or more
  /// equal roads with two lanes a way get lights, the rest stop all ways.
  auto,

  /// Traffic lights cycling through phases.
  lights,

  /// The lower-ranked roads stop at the line, then give way.
  stop,

  /// The lower-ranked roads give way (slowing, stopping only for traffic).
  giveWay,

  /// Every road stops; then first come, first served.
  allWayStop,

  /// No signs: give way to traffic from the driving side's other hand
  /// (from the right when keeping right), and across oncoming traffic.
  uncontrolled,
}

/// Where a lane or a light's phase lets traffic go, as bits of a mask:
/// [left], [straight], [right] and [uTurn], whichever side traffic keeps to.
abstract final class TrafficMoves {
  /// Turning left.
  static const int left = 1;

  /// Straight on.
  static const int straight = 2;

  /// Turning right.
  static const int right = 4;

  /// Turning back (at a dead end).
  static const int uTurn = 8;

  /// Every way.
  static const int all = 15;

  /// The bit of a turn of [kind], keeping to [side]: a near turn is a right
  /// one when keeping right.
  static int of(TurnKind kind, DrivingSide side) => switch (kind) {
    TurnKind.straight => straight,
    TurnKind.uTurn => uTurn,
    TurnKind.near => side == DrivingSide.right ? right : left,
    TurnKind.far => side == DrivingSide.right ? left : right,
  };

  /// [mask] as letters (L S R U), a dash for none.
  static String label(int mask) {
    final parts = [
      if (mask & left != 0) 'L',
      if (mask & straight != 0) 'S',
      if (mask & right != 0) 'R',
      if (mask & uTurn != 0) 'U',
    ];
    return parts.isEmpty ? '-' : parts.join(' ');
  }
}

/// The compass bearing of a junction's road, in degrees: which way it
/// leaves the junction's middle, turned about the up axis from +Z toward +X
/// (0 to 360). Turn bans and light phases name a junction's roads by it, so
/// they hold when the roads are split, joined or renamed; a saved bearing
/// matches the road within [reach] degrees of it.
abstract final class TrafficBearing {
  /// How far apart a saved bearing and a road's may be and still match.
  static const double reach = 30;

  /// The bearing of the level direction ([x], [z]).
  static double of(double x, double z) {
    final b = math.atan2(x, z) * 180 / math.pi;
    return b < 0 ? b + 360 : b;
  }

  /// How far apart bearings [a] and [b] are, 0 to 180.
  static double apart(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }
}

/// Moves ([TrafficMoves] bits) for the road along [bearing]
/// ([TrafficBearing]) at a junction: turns banned from it, or the turns a
/// light's phase lets it take.
final class TrafficRoadMoves {
  /// [moves] for the road at [bearing].
  const TrafficRoadMoves(this.bearing, this.moves);

  /// Which road ([TrafficBearing]).
  final double bearing;

  /// Its moves.
  final int moves;

  /// As saved.
  Map<String, Object?> toJson() => {'bearing': bearing, 'moves': moves};

  /// Read back; null for something that is not one.
  static TrafficRoadMoves? fromJson(Object? json) {
    if (json is! Map) return null;
    final b = json['bearing'], m = json['moves'];
    if (b is! num || m is! num) return null;
    return TrafficRoadMoves(b.toDouble(), m.toInt() & TrafficMoves.all);
  }

  @override
  bool operator ==(Object other) => other is TrafficRoadMoves && other.bearing == bearing && other.moves == moves;

  @override
  int get hashCode => Object.hash(bearing, moves);

  @override
  String toString() => '${bearing.toStringAsFixed(0)}°: ${TrafficMoves.label(moves)}';
}

/// One phase of a junction's lights: the moves ([TrafficMoves]) roads get
/// green for, and for how long.
final class TrafficLightPhase {
  /// A phase of [green] seconds letting [moves] go.
  const TrafficLightPhase({this.green = 12, this.moves = const []});

  /// Its green, seconds (its amber and all-red are the junction's).
  final double green;

  /// The roads let go, by bearing, and where each may go.
  final List<TrafficRoadMoves> moves;

  /// A copy with [green] or [moves] changed.
  TrafficLightPhase copyWith({double? green, List<TrafficRoadMoves>? moves}) =>
      TrafficLightPhase(green: green ?? this.green, moves: moves ?? this.moves);

  /// As saved.
  Map<String, Object?> toJson() => {
    'green': green,
    'moves': [for (final m in moves) m.toJson()],
  };

  /// Read back; null for something that is not one.
  static TrafficLightPhase? fromJson(Object? json) {
    if (json is! Map) return null;
    final g = json['green'];
    final list = json['moves'];
    return TrafficLightPhase(
      green: g is num ? g.toDouble() : 12,
      moves: [if (list is List) for (final m in list) ?TrafficRoadMoves.fromJson(m)],
    );
  }

  @override
  bool operator ==(Object other) =>
      other is TrafficLightPhase && other.green == green && other.moves.length == moves.length && _same(other.moves, moves);

  static bool _same(List<TrafficRoadMoves> a, List<TrafficRoadMoves> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(green, Object.hashAll(moves));
}

/// Which roads a junction's lights let go together.
enum LightPhasing {
  /// Roads facing each other go together; a turn across the oncoming road
  /// gives way to it.
  pairs,

  /// One road at a time: every turn protected.
  eachRoad,
}

/// A road: lanes each way along the [Spline3DComponent] on its entity (its
/// centre line), with markings, kerbs and sidewalks. Where its ends lie at
/// a [Junction3DComponent] they join that junction; an end anywhere else is
/// a dead end where cars turn round.
///
/// Lanes "forward" run the way the spline is drawn; "backward" the other
/// way. Each direction keeps to [TrafficSettings3DComponent.drivingSide].
class Road3DComponent extends Component implements SolidShapeSource {
  /// A road; the defaults are a town street, one lane each way.
  Road3DComponent({
    this.lanesForward = 1,
    this.lanesBackward = 1,
    this.laneWidth = 3.25,
    this.median = 0,
    this.sidewalkWidth = 2.5,
    this.kerbHeight = 0.15,
    this.speedLimit = 13.9,
    this.rank = 0,
    this.markings = true,
    this.crosswalkAtStart = true,
    this.crosswalkAtEnd = true,
    List<int>? arrowsAtStart,
    List<int>? arrowsAtEnd,
    this.streetLights = 0,
    this.asphaltColor = const Color(0xFF3B3E44),
    this.sidewalkColor = const Color(0xFFB9B4AA),
  }) : arrowsAtStart = arrowsAtStart ?? [],
       arrowsAtEnd = arrowsAtEnd ?? [];

  /// Lanes the way the spline runs, and the other way (0 makes it one-way).
  int lanesForward, lanesBackward;

  /// A lane's width, metres.
  double laneWidth;

  /// A gap between the two directions, metres (0: a line between them).
  double median;

  /// Each sidewalk's width, metres; 0 for none.
  double sidewalkWidth;

  /// How high the kerb lifts the sidewalk, metres.
  double kerbHeight;

  /// The speed limit, metres a second (13.9 is 50 km/h).
  double speedLimit;

  /// Its importance at junctions: a road of lower rank gives way to one of
  /// higher rank (under signs, or [JunctionControl.auto]).
  int rank;

  /// Whether it is painted (centre, lane and edge lines, stop lines).
  bool markings;

  /// Whether it has a zebra crossing where its start, and where its end,
  /// meets a junction.
  bool crosswalkAtStart, crosswalkAtEnd;

  /// Where each lane arriving at its end (its forward lanes) and at its
  /// start (its backward lanes) may go at the junction there: bits of
  /// [TrafficMoves], the innermost lane (next to the centre line) first.
  /// Empty, or 0 for a lane, picks for it: straight on from every lane, a
  /// near turn from the outermost, a far turn from the innermost.
  List<int> arrowsAtStart, arrowsAtEnd;

  /// Whether a zebra crossing is drawn at its end ([atEnd]) or start.
  bool crosswalkAt({required bool atEnd}) => atEnd ? crosswalkAtEnd : crosswalkAtStart;

  /// The arrows of the lanes arriving at its end ([atEnd]) or start.
  List<int> arrowsAt({required bool atEnd}) => atEnd ? arrowsAtEnd : arrowsAtStart;

  /// Street lamps along its sidewalks every this many metres (the two
  /// sides staggered); 0 for none. They light up while the level's
  /// [TrafficSettings3DComponent.lightsOn].
  double streetLights;

  /// Its asphalt's and its sidewalks' colours.
  Color asphaltColor, sidewalkColor;

  /// Whether its street lamps are lit now. Runtime only: the traffic system
  /// sets it from [TrafficSettings3DComponent.lightsOn].
  bool lit = false;

  /// Its width from the centre line to its asphalt's edge on each side.
  double get halfAsphalt => median / 2 + laneWidth * (lanesForward > lanesBackward ? lanesForward : lanesBackward);

  /// Its meshes, made by the traffic system from its network: what draws
  /// it and what it collides as (a `Collider3DComponent` set to match its
  /// shape). Runtime only.
  RoadMeshData? mesh;

  @override
  Object get solidKey => mesh ?? _noMesh;

  @override
  List<SolidPart> get solidParts {
    final m = mesh;
    return m == null || m.solid.triangleCount == 0 ? const [] : [m.solid];
  }

  /// Equal while what it builds stays the same.
  Object get roadKey => (
    lanesForward,
    lanesBackward,
    laneWidth,
    median,
    sidewalkWidth,
    kerbHeight,
    speedLimit,
    rank,
    markings,
    crosswalkAtStart,
    crosswalkAtEnd,
    Object.hashAll(arrowsAtStart),
    Object.hashAll(arrowsAtEnd),
    streetLights,
  );
}

/// Where roads meet: the roads whose ends lie within reach of its entity
/// join here, their lanes connected by turns through it.
class Junction3DComponent extends Component implements SolidShapeSource {
  /// A junction; its control picked from its roads.
  Junction3DComponent({
    this.control = JunctionControl.auto,
    this.radius = 0,
    this.cornerRadius = 4,
    this.phasing = LightPhasing.pairs,
    this.greenTime = 12,
    this.amberTime = 3,
    this.allRedTime = 1.5,
    this.offset = 0,
    List<TrafficRoadMoves>? bans,
    List<TrafficLightPhase>? phases,
  }) : bans = bans ?? [],
       phases = phases ?? [];

  /// Who goes when.
  JunctionControl control;

  /// How far from its middle the roads' lanes stop, metres: the box cars
  /// turn through. 0 works it out from its roads: their widest asphalt
  /// plus [cornerRadius].
  double radius;

  /// How round its kerbs' corners are, metres: room for a car to turn into
  /// the nearest lane (a car turns no tighter than about 5 m).
  double cornerRadius;

  /// Which roads its lights let go together (unless [phases] says).
  LightPhasing phasing;

  /// How long each phase's green (unless [phases] says), amber and all-red
  /// last, seconds.
  double greenTime, amberTime, allRedTime;

  /// Turns nobody takes here.
  List<TrafficRoadMoves> bans;

  /// Its lights' phases, by hand: which roads go together, where to, for
  /// how long. Empty: made from [phasing] and [greenTime].
  List<TrafficLightPhase> phases;

  /// The moves banned for the road at [bearing] ([TrafficBearing]).
  int bannedAt(double bearing) {
    var mask = 0;
    for (final b in bans) {
      if (TrafficBearing.apart(b.bearing, bearing) <= TrafficBearing.reach) mask |= b.moves;
    }
    return mask;
  }

  /// Seconds into its cycle it starts at: lights down a street offset by
  /// the time to drive between them make a green wave.
  double offset;

  /// Its meshes, made by the traffic system: its asphalt, corners, lights
  /// and signs. Runtime only.
  RoadMeshData? mesh;

  /// The junction as traffic drives it (its lights' state). Runtime only.
  TrafficJunction? live;

  @override
  Object get solidKey => mesh ?? _noMesh;

  @override
  List<SolidPart> get solidParts {
    final m = mesh;
    return m == null || m.solid.triangleCount == 0 ? const [] : [m.solid];
  }

  /// Equal while what it builds stays the same.
  Object get junctionKey => (
    control,
    radius,
    cornerRadius,
    phasing,
    greenTime,
    amberTime,
    allRedTime,
    offset,
    Object.hashAll(bans),
    Object.hashAll(phases),
  );
}

/// A kind of vehicle traffic is made of: a car prefab (its model, wheels
/// and physics, as a racing car's) and how often it turns up.
final class TrafficVehicleChoice {
  /// [prefab] coming up [weight] times as often as a vehicle of weight 1.
  const TrafficVehicleChoice(this.prefab, {this.weight = 1});

  /// The car's prefab: a top entity with its model, a `Collider3DComponent`,
  /// a `RigidBody3DComponent` and a `WheeledVehicle3DComponent`, and
  /// wheel children with `VehicleWheel3DComponent`s.
  final String prefab;

  /// How often it turns up, against the others.
  final double weight;

  /// As saved.
  Map<String, Object?> toJson() => {'prefab': prefab, 'weight': weight};

  /// Read back; null for something that is not one.
  static TrafficVehicleChoice? fromJson(Object? json) {
    if (json is! Map) return null;
    final prefab = json['prefab'];
    if (prefab is! String || prefab.isEmpty) return null;
    final weight = json['weight'];
    return TrafficVehicleChoice(prefab, weight: weight is num ? weight.toDouble() : 1);
  }

  @override
  bool operator ==(Object other) => other is TrafficVehicleChoice && other.prefab == prefab && other.weight == weight;

  @override
  int get hashCode => Object.hash(prefab, weight);
}

/// A level's traffic: which side it keeps to, what it is made of and how
/// much of it there is round the player. One per level.
class TrafficSettings3DComponent extends Component {
  /// Settings; [vehicles] empty spawns nothing (the roads still work for
  /// cars placed by hand and for pedestrians).
  TrafficSettings3DComponent({
    this.drivingSide = DrivingSide.right,
    List<TrafficVehicleChoice>? vehicles,
    this.density = 10,
    this.maxCars = 0,
    this.spawnRadius = 0,
    this.physicsRadius = 0,
    this.seed = 1,
    this.hornSound = '',
    this.enabled = true,
    this.lightsOn = false,
  }) : vehicles = vehicles ?? [];

  /// Which side traffic keeps to.
  DrivingSide drivingSide;

  /// The vehicles spawned, and how often each.
  List<TrafficVehicleChoice> vehicles;

  /// Cars per kilometre of lane round the player.
  double density;

  /// The most cars at once; 0 for the quality's (`TrafficQuality`).
  int maxCars;

  /// How far round the player cars live, metres; 0 for the quality's.
  double spawnRadius;

  /// How near the player cars drive on physics, metres; 0 for the
  /// quality's. Further off they glide along their lanes.
  double physicsRadius;

  /// Seeds the choices (vehicles, routes, drivers), so a run repeats.
  int seed;

  /// A horn's sound, played where a car honks; empty for none (the
  /// `TrafficHornEvent` fires either way).
  String hornSound;

  /// Whether cars spawn at all.
  bool enabled;

  /// Whether the street's lights are on (at night): street lamps lit, and
  /// cars' head and tail lights. Brake lights show either way.
  bool lightsOn;

  /// Goes up each step while any car's lights show: what draws them draws
  /// them again. Runtime only.
  int lightsRevision = 0;
}

/// The key of a road or junction with no mesh yet.
const Object _noMesh = Object();
