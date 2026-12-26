import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart' show Icons;
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

import '../drive/traffic_cars.dart';
import '../drive/traffic_system.dart';
import '../render/road_render.dart';
import '../roads/traffic_components.dart';

/// City traffic in 3-D: roads ([Road3DComponent] on a world builder spline)
/// meeting at junctions ([Junction3DComponent]), and cars that spawn round
/// the player ([TrafficSettings3DComponent]) and drive them by the rules.
///
/// ```dart
/// final engine = Engine(config: EngineConfig(
///   extensions: [WorldBuilderKit.extension, TrafficKit.extension],
///   services: [Graphics3D(), Physics3D()],
/// ));
/// await engine.initialize();
/// TrafficKit.systems(engine).forEach(engine.world.addSystem);
/// await SceneLoader.loadAsset(engine.world, 'assets/scenes/city.scene.json');
/// ```
///
/// The app builds Jolt (`hooks: user_defines: just_jolt: build: true`):
/// cars near the player drive on its wheeled vehicles.
abstract final class TrafficKit {
  /// Give it to the engine: the components (saved, loaded, shown in the
  /// editor) and what draws the roads.
  static const ContextExtension extension = _TrafficExtension();

  /// The id its extension installs under.
  static const String id = 'just_traffic_kit';

  /// The quality for the platform it runs on: a phone's on Android and iOS.
  static TrafficQuality get platformQuality => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)
      ? TrafficQuality.phone
      : TrafficQuality.desktop;

  /// The traffic system, following [engine]'s camera (when nothing streams)
  /// at [quality] (the platform's when null).
  static List<System> systems(Engine engine, {TrafficQuality? quality}) => [
    TrafficSystem(
      quality: quality ?? platformQuality,
      view: () {
        final c = engine.rendering.camera;
        final q = Quaternion.identity();
        c.orientationInto(q);
        final forward = Vector3(0, 0, 1);
        q.rotate(forward);
        return (position: Vector3(c.position.dx, c.position.dy, c.z), forward: forward);
      },
    ),
  ];

  /// Reads every vehicle [world]'s traffic spawns, its prefab and its
  /// models, so the first cars come at once. `SceneLoader.loadAsset` does it
  /// for a level from a file; await this for one made in code.
  static Future<void> ready(World world) => world.context.sceneNeeds.loadFor(world);

  // What a level's traffic will spawn, read as the level loads.
  static void _needs(TrafficSettings3DComponent settings, SceneNeeds needs) {
    if (!settings.enabled) return;
    for (final v in settings.vehicles) {
      if (v.weight > 0 && v.prefab.isNotEmpty) needs.prefabs.add(v.prefab);
    }
  }

  /// How they are saved, loaded and shown.
  static List<ComponentDefinition> get definitions => [road, junction, settings, obstacle, carLights];

  /// The field types they save through beyond the engine's own.
  static List<FieldType> get fieldTypes => const [_side, _control, _phasing];

  static const String _group = 'Traffic';
  static const Color _accent = Color(0xFFE0A21B);

  static const _side = EnumFieldType(DrivingSide.values, fallback: DrivingSide.right, id: 'traffic.drivingSide');
  static const _control = EnumFieldType(JunctionControl.values, fallback: JunctionControl.auto, id: 'traffic.junctionControl');
  static const _phasing = EnumFieldType(LightPhasing.values, fallback: LightPhasing.pairs, id: 'traffic.lightPhasing');

  static FieldHint _num(String label, String suffix, {double step = 0.05, int digits = 2, String? description}) =>
      FieldHint(label: label, description: description, scrub: ScrubHint(step: step, fractionDigits: digits, suffix: suffix));

  static FieldDefinition _decimal<T extends Component>(String name, double Function(T c) read, void Function(T c, double v) write, {double? min = 0}) =>
      FieldDefinition(name: name, kind: FieldTypes.decimal, read: (c) => read(c as T), write: (c, v) => write(c as T, (v as num).toDouble()), min: min);

  static FieldDefinition _int<T extends Component>(String name, int Function(T c) read, void Function(T c, int v) write, {int? min = 0}) =>
      FieldDefinition(name: name, kind: FieldTypes.integer, read: (c) => read(c as T), write: (c, v) => write(c as T, (v as num).toInt()), min: min?.toDouble());

  static FieldDefinition _masks<T extends Component>(String name, List<int> Function(T c) read, void Function(T c, List<int> v) write) => FieldDefinition(
    name: name,
    kind: FieldTypes.list,
    read: (c) => List<int>.of(read(c as T)),
    write: (c, v) => write(c as T, [for (final m in v as List) m is num ? m.toInt() & TrafficMoves.all : 0]),
  );

  static FieldDefinition _bool<T extends Component>(String name, bool Function(T c) read, void Function(T c, bool v) write) =>
      FieldDefinition(name: name, kind: FieldTypes.boolean, read: (c) => read(c as T), write: (c, v) => write(c as T, v as bool));

  static FieldDefinition _text<T extends Component>(String name, String Function(T c) read, void Function(T c, String v) write) =>
      FieldDefinition(name: name, kind: FieldTypes.text, read: (c) => read(c as T), write: (c, v) => write(c as T, v as String));

  static FieldDefinition _color<T extends Component>(String name, Color Function(T c) read, void Function(T c, Color v) write) =>
      FieldDefinition(name: name, kind: FieldTypes.color, read: (c) => read(c as T), write: (c, v) => write(c as T, v as Color));

  static FieldDefinition _enum<T extends Component, E extends Enum>(String name, EnumFieldType<E> type, E Function(T c) read, void Function(T c, E v) write) =>
      FieldDefinition(name: name, kind: type, read: (c) => read(c as T), write: (c, v) => write(c as T, v as E));

  static FieldDefinition _vector3<T extends Component>(String name, Vector3 Function(T c) read, void Function(T c, Vector3 v) write) =>
      FieldDefinition(name: name, kind: FieldTypes.vector3, read: (c) => Vector3.copy(read(c as T)), write: (c, v) => write(c as T, Vector3.copy(v as Vector3)));

  static FieldDefinition _vector2<T extends Component>(String name, Vector2 Function(T c) read, void Function(T c, Vector2 v) write) =>
      FieldDefinition(name: name, kind: FieldTypes.vector2, read: (c) => Vector2.copy(read(c as T)), write: (c, v) => write(c as T, Vector2.copy(v as Vector2)));

  /// [Road3DComponent].
  static ComponentDefinition<Road3DComponent> get road => ComponentDefinition<Road3DComponent>(
    type: 'Road3DComponent',
    id: 'traffic_road_3d_5c1e7a02',
    create: Road3DComponent.new,
    hints: ComponentHints(
      dimensions: Dimensions.threeD,
      name: 'Road',
      group: _group,
      description: 'A road along the spline on this entity: lanes each way, markings, kerbs and sidewalks. Its ends join the junctions they lie at.',
      icon: Icons.add_road,
      accentColor: _accent,
      fields: {
        'lanesForward': const FieldHint(label: 'Lanes forward', description: 'The way the spline is drawn.'),
        'lanesBackward': const FieldHint(label: 'Lanes back', description: '0: one-way.'),
        'laneWidth': _num('Lane width', 'm'),
        'median': _num('Median', 'm', description: 'A gap between the two directions.'),
        'sidewalkWidth': _num('Sidewalks', 'm', description: '0 for none.'),
        'kerbHeight': _num('Kerb', 'm', step: 0.01),
        'speedLimit': _num('Speed limit', 'm/s', step: 0.5, digits: 1, description: '13.9 is 50 km/h.'),
        'rank': const FieldHint(label: 'Rank', description: 'Lower-ranked roads give way at junctions.'),
        'markings': const FieldHint(label: 'Markings'),
        'crosswalkAtStart': const FieldHint(label: 'Crossing at start', description: 'A zebra crossing where its start meets a junction.'),
        'crosswalkAtEnd': const FieldHint(label: 'Crossing at end', description: 'A zebra crossing where its end meets a junction.'),
        'arrowsAtStart': const FieldHint(label: 'Arrows at start', description: 'Where each lane arriving at its start may go (innermost first); empty picks.'),
        'arrowsAtEnd': const FieldHint(label: 'Arrows at end', description: 'Where each lane arriving at its end may go (innermost first); empty picks.'),
        'streetLights': _num('Street lamps', 'm', step: 1, digits: 0, description: 'A lamp along each sidewalk every this many metres; 0 for none.'),
        'asphaltColor': const FieldHint(label: 'Asphalt'),
        'sidewalkColor': const FieldHint(label: 'Sidewalk'),
      },
    ),
    fields: [
      _int<Road3DComponent>('lanesForward', (c) => c.lanesForward, (c, v) => c.lanesForward = v.clamp(0, 6)),
      _int<Road3DComponent>('lanesBackward', (c) => c.lanesBackward, (c, v) => c.lanesBackward = v.clamp(0, 6)),
      _decimal<Road3DComponent>('laneWidth', (c) => c.laneWidth, (c, v) => c.laneWidth = v.clamp(2.0, 6.0)),
      _decimal<Road3DComponent>('median', (c) => c.median, (c, v) => c.median = v),
      _decimal<Road3DComponent>('sidewalkWidth', (c) => c.sidewalkWidth, (c, v) => c.sidewalkWidth = v),
      _decimal<Road3DComponent>('kerbHeight', (c) => c.kerbHeight, (c, v) => c.kerbHeight = v),
      _decimal<Road3DComponent>('speedLimit', (c) => c.speedLimit, (c, v) => c.speedLimit = v.clamp(1.0, 60.0)),
      _int<Road3DComponent>('rank', (c) => c.rank, (c, v) => c.rank = v, min: null),
      _bool<Road3DComponent>('markings', (c) => c.markings, (c, v) => c.markings = v),
      _bool<Road3DComponent>('crosswalkAtStart', (c) => c.crosswalkAtStart, (c, v) => c.crosswalkAtStart = v),
      _bool<Road3DComponent>('crosswalkAtEnd', (c) => c.crosswalkAtEnd, (c, v) => c.crosswalkAtEnd = v),
      _masks<Road3DComponent>('arrowsAtStart', (c) => c.arrowsAtStart, (c, v) => c.arrowsAtStart = v),
      _masks<Road3DComponent>('arrowsAtEnd', (c) => c.arrowsAtEnd, (c, v) => c.arrowsAtEnd = v),
      _decimal<Road3DComponent>('streetLights', (c) => c.streetLights, (c, v) => c.streetLights = v),
      _color<Road3DComponent>('asphaltColor', (c) => c.asphaltColor, (c, v) => c.asphaltColor = v),
      _color<Road3DComponent>('sidewalkColor', (c) => c.sidewalkColor, (c, v) => c.sidewalkColor = v),
    ],
  );

  /// [Junction3DComponent].
  static ComponentDefinition<Junction3DComponent> get junction => ComponentDefinition<Junction3DComponent>(
    type: 'Junction3DComponent',
    id: 'traffic_junction_3d_8d24b6f1',
    create: Junction3DComponent.new,
    hints: ComponentHints(
      dimensions: Dimensions.threeD,
      name: 'Junction',
      group: _group,
      description: 'Where roads meet: the road ends lying here join, their lanes connected by turns; lights or signs say who goes.',
      icon: Icons.traffic,
      accentColor: _accent,
      fields: {
        'control': const FieldHint(label: 'Control', description: 'Auto picks from its roads.'),
        'radius': _num('Box', 'm', description: 'How far out its roads stop; 0 works it out.'),
        'cornerRadius': _num('Corners', 'm'),
        'phasing': const FieldHint(label: 'Phases', description: 'Lights: facing roads together, or one road at a time.'),
        'greenTime': _num('Green', 's', step: 0.5, digits: 1),
        'amberTime': _num('Amber', 's', step: 0.5, digits: 1),
        'allRedTime': _num('All red', 's', step: 0.5, digits: 1),
        'offset': _num('Offset', 's', step: 0.5, digits: 1, description: 'Into the cycle it starts: offsets down a street make a green wave.'),
        'bans': const FieldHint(label: 'Banned turns', description: 'Turns nobody takes, by the bearing of the road they are from.'),
        'phases': const FieldHint(label: 'Light phases', description: 'By hand: which roads go together, where to, for how long. Empty: from Phases and Green.'),
      },
    ),
    fields: [
      _enum<Junction3DComponent, JunctionControl>('control', _control, (c) => c.control, (c, v) => c.control = v),
      _decimal<Junction3DComponent>('radius', (c) => c.radius, (c, v) => c.radius = v),
      _decimal<Junction3DComponent>('cornerRadius', (c) => c.cornerRadius, (c, v) => c.cornerRadius = v),
      _enum<Junction3DComponent, LightPhasing>('phasing', _phasing, (c) => c.phasing, (c, v) => c.phasing = v),
      _decimal<Junction3DComponent>('greenTime', (c) => c.greenTime, (c, v) => c.greenTime = v.clamp(1.0, 120.0)),
      _decimal<Junction3DComponent>('amberTime', (c) => c.amberTime, (c, v) => c.amberTime = v.clamp(0.5, 10.0)),
      _decimal<Junction3DComponent>('allRedTime', (c) => c.allRedTime, (c, v) => c.allRedTime = v),
      _decimal<Junction3DComponent>('offset', (c) => c.offset, (c, v) => c.offset = v, min: null),
      FieldDefinition(
        name: 'bans',
        kind: FieldTypes.list,
        read: (c) => [for (final b in (c as Junction3DComponent).bans) b.toJson()],
        write: (c, v) => (c as Junction3DComponent).bans = [for (final item in v as List) ?TrafficRoadMoves.fromJson(item)],
      ),
      FieldDefinition(
        name: 'phases',
        kind: FieldTypes.list,
        read: (c) => [for (final p in (c as Junction3DComponent).phases) p.toJson()],
        write: (c, v) => (c as Junction3DComponent).phases = [for (final item in v as List) ?TrafficLightPhase.fromJson(item)],
      ),
    ],
  );

  /// [TrafficSettings3DComponent].
  static ComponentDefinition<TrafficSettings3DComponent> get settings => ComponentDefinition<TrafficSettings3DComponent>(
    type: 'TrafficSettings3DComponent',
    id: 'traffic_settings_3d_2f9b0c47',
    create: TrafficSettings3DComponent.new,
    hints: ComponentHints(
      dimensions: Dimensions.threeD,
      name: 'Traffic',
      group: _group,
      description: "The level's traffic: which side it keeps to, the cars it is made of, and how much of it there is round the player.",
      icon: Icons.directions_car,
      accentColor: _accent,
      fields: {
        'drivingSide': const FieldHint(label: 'Drive on the'),
        'vehicles': const FieldHint(label: 'Vehicles', description: 'Car prefabs and how often each comes.'),
        'density': _num('Density', '/km', step: 0.5, digits: 1, description: 'Cars a kilometre of lane.'),
        'maxCars': const FieldHint(label: 'Most cars', description: "0: the platform's."),
        'spawnRadius': _num('Reach', 'm', step: 1, digits: 0, description: "How far round the player cars live; 0: the platform's."),
        'physicsRadius': _num('Physics within', 'm', step: 1, digits: 0, description: "0: the platform's."),
        'seed': const FieldHint(label: 'Seed'),
        'hornSound': const FieldHint(label: 'Horn sound'),
        'enabled': const FieldHint(label: 'Spawning'),
        'lightsOn': const FieldHint(label: 'Lights on', description: "Night: street lamps lit, cars' head and tail lights."),
      },
    ),
    fields: [
      _bool<TrafficSettings3DComponent>('lightsOn', (c) => c.lightsOn, (c, v) => c.lightsOn = v),
      _enum<TrafficSettings3DComponent, DrivingSide>('drivingSide', _side, (c) => c.drivingSide, (c, v) => c.drivingSide = v),
      FieldDefinition(
        name: 'vehicles',
        kind: FieldTypes.list,
        read: (c) => [for (final v in (c as TrafficSettings3DComponent).vehicles) v.toJson()],
        write: (c, v) => (c as TrafficSettings3DComponent).vehicles = [
          for (final item in v as List) ?TrafficVehicleChoice.fromJson(item),
        ],
      ),
      _decimal<TrafficSettings3DComponent>('density', (c) => c.density, (c, v) => c.density = v),
      _int<TrafficSettings3DComponent>('maxCars', (c) => c.maxCars, (c, v) => c.maxCars = v),
      _decimal<TrafficSettings3DComponent>('spawnRadius', (c) => c.spawnRadius, (c, v) => c.spawnRadius = v),
      _decimal<TrafficSettings3DComponent>('physicsRadius', (c) => c.physicsRadius, (c, v) => c.physicsRadius = v),
      _int<TrafficSettings3DComponent>('seed', (c) => c.seed, (c, v) => c.seed = v, min: null),
      _text<TrafficSettings3DComponent>('hornSound', (c) => c.hornSound, (c, v) => c.hornSound = v),
      _bool<TrafficSettings3DComponent>('enabled', (c) => c.enabled, (c, v) => c.enabled = v),
    ],
  );

  /// [TrafficObstacle3DComponent].
  static ComponentDefinition<TrafficObstacle3DComponent> get obstacle => ComponentDefinition<TrafficObstacle3DComponent>(
    type: 'TrafficObstacle3DComponent',
    id: 'traffic_obstacle_3d_71a3e5d9',
    create: TrafficObstacle3DComponent.new,
    hints: ComponentHints(
      dimensions: Dimensions.threeD,
      name: 'Traffic Obstacle',
      group: _group,
      description: "Something traffic must not hit (the player's car, a parked van): cars brake for it, honk, and go round it when it stays put.",
      icon: Icons.report,
      accentColor: _accent,
      fields: {
        'halfLength': _num('Half length', 'm'),
        'halfWidth': _num('Half width', 'm'),
        'stuck': const FieldHint(label: 'Stays put', description: 'Cars go round it rather than wait.'),
        'enabled': const FieldHint(label: 'Seen'),
      },
    ),
    fields: [
      _decimal<TrafficObstacle3DComponent>('halfLength', (c) => c.halfLength, (c, v) => c.halfLength = v),
      _decimal<TrafficObstacle3DComponent>('halfWidth', (c) => c.halfWidth, (c, v) => c.halfWidth = v),
      _bool<TrafficObstacle3DComponent>('stuck', (c) => c.stuck, (c, v) => c.stuck = v),
      _bool<TrafficObstacle3DComponent>('enabled', (c) => c.enabled, (c, v) => c.enabled = v),
    ],
  );

  /// [CarLights3DComponent].
  static ComponentDefinition<CarLights3DComponent> get carLights => ComponentDefinition<CarLights3DComponent>(
    type: 'CarLights3DComponent',
    id: 'traffic_car_lights_3d_4b8e21c6',
    create: CarLights3DComponent.new,
    hints: ComponentHints(
      dimensions: Dimensions.threeD,
      name: 'Car Lights',
      group: _group,
      description: "Where a car's head and tail lights are, the left ones (the right ones mirror them): without it they go at the ends of its collider.",
      icon: Icons.highlight,
      accentColor: _accent,
      fields: {
        'headlight': const FieldHint(label: 'Headlight', description: 'The left one: +X its left, -Z its front, +Y down.'),
        'taillight': const FieldHint(label: 'Tail light', description: 'The left one.'),
        'headlightSize': const FieldHint(label: 'Headlight size', description: 'Width and height, metres.'),
        'taillightSize': const FieldHint(label: 'Tail light size', description: 'Width and height, metres.'),
      },
    ),
    fields: [
      _vector3<CarLights3DComponent>('headlight', (c) => c.headlight, (c, v) => c.headlight = v),
      _vector3<CarLights3DComponent>('taillight', (c) => c.taillight, (c, v) => c.taillight = v),
      _vector2<CarLights3DComponent>('headlightSize', (c) => c.headlightSize, (c, v) => c.headlightSize = v),
      _vector2<CarLights3DComponent>('taillightSize', (c) => c.taillightSize, (c, v) => c.taillightSize = v),
    ],
  );
}

final class _TrafficExtension implements RefreshableExtension {
  const _TrafficExtension();

  @override
  String get id => TrafficKit.id;

  @override
  void install(EngineContext context) {
    // Roads are the world builder kit's splines.
    context.install(WorldBuilderKit.extension);
    context.fieldTypes.registerAll(TrafficKit.fieldTypes, ifAbsent: true);
    context.definitions.registerAll(TrafficKit.definitions, ifAbsent: true);
    context.renderProviders
      ..register(RoadRenderProvider())
      ..register(JunctionRenderProvider())
      ..register(CarLightsRenderProvider());
    context.sceneNeeds.register<TrafficSettings3DComponent>(TrafficKit._needs);
  }

  @override
  void refresh(EngineContext context) {
    context.fieldTypes.registerAll(TrafficKit.fieldTypes, override: true);
    context.definitions.refresh(TrafficKit.definitions);
  }
}
