// The traffic system on Jolt: a city of four blocks under lights, cars
// spawned from a car prefab round a player who drives through it; the
// nearest on physics, the rest on rails.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

const _dt = 1 / 60;
final _backend = JoltPhysicsEngine();
const _prefab = 'test/car.prefab.json';

/// A family car 4.2 m long, its origin on the ground: body, collider,
/// vehicle, four wheels.
Map<String, Object?> _carPrefab() {
  Map<String, Object?> wheel(String id, int index, double x, double z) => {
    'id': id,
    'name': id,
    'parent': 'car',
    'components': [
      {
        'type': 'TransformComponent',
        'fields': {
          'position': {'x': x, 'y': -0.35, 'z': z},
        },
      },
      {
        'type': 'VehicleWheel3DComponent',
        'fields': {'wheel': index},
      },
    ],
  };
  return {
    'formatVersion': 1,
    'name': 'Test Car',
    'sceneFormat': SceneFormat.current,
    'entities': [
      {
        'id': 'car',
        'name': 'Test Car',
        'components': [
          {'type': 'TransformComponent', 'fields': <String, Object?>{}},
          {
            'type': 'Collider3DComponent',
            'fields': {
              'shape': 'box',
              'size': {'x': 1.9, 'y': 1.0, 'z': 4.2},
              'offset': {'x': 0, 'y': -0.95, 'z': 0},
            },
          },
          {
            'type': 'RigidBody3DComponent',
            'fields': {'mass': 1300.0, 'friction': 0.35, 'angularDamping': 0.3, 'canSleep': false, 'continuousCollision': true},
          },
          {
            'type': 'WheeledVehicle3DComponent',
            'fields': {
              'frontWheel': {'x': 0.8, 'y': -0.56, 'z': -1.3},
              'rearWheel': {'x': 0.8, 'y': -0.56, 'z': 1.3},
              'frontWheelRadius': 0.35,
              'rearWheelRadius': 0.35,
              'wheelWidth': 0.25,
              'suspensionMinLength': 0.02,
              'suspensionMaxLength': 0.27,
              'suspensionFrequency': 1.8,
              'suspensionDamping': 0.75,
              'antiRollStiffness': 3000.0,
              'maxSteerAngle': 0.55,
              'drive': 'front',
              'engineTorque': 470.0,
              'maxBrakeTorque': 2000.0,
              'frontGrip': 1.15,
              'rearGrip': 1.1,
              'traction': 1.2,
              'centerOfMassOffset': {'x': 0, 'y': 0.45, 'z': 0},
            },
          },
        ],
      },
      wheel('wheel_fl', 0, 0.8, -1.3),
      wheel('wheel_fr', 1, -0.8, -1.3),
      wheel('wheel_rl', 2, 0.8, 1.3),
      wheel('wheel_rr', 3, -0.8, 1.3),
    ],
  };
}

/// A city of [n] × [n] blocks of [block] metres: two-lane streets, lights
/// at every crossing of four, a flat ground, and a player.
(World, Entity player) _city({int n = 2, double block = 100, int lanes = 2, int maxCars = 24}) {
  final physics = _backend.createWorld(Physics3DWorldSettings());
  final context = EngineContext(extensions: [BuiltInComponents.extension, Physics3D()])..install(TrafficKit.extension);
  context.prefabs = (path) async => PrefabFile.fromJson(_carPrefab());
  final world = World(context: context)..initialize();
  world.addSystem(Physics3DSystem(physics));
  world.addSystem(TrafficSystem(quality: const TrafficQuality(maxCars: 40, spawnRadius: 200, physicsRadius: 60, maxPhysicsCars: 10)));
  addTearDown(() {
    world.dispose();
    physics.dispose();
    context.dispose();
  });
  return (world, _streets(world, n: n, block: block, lanes: lanes, maxCars: maxCars));
}

/// That city's streets, ground and settings, and the player in it.
Entity _streets(World world, {int n = 2, double block = 100, int lanes = 2, int maxCars = 24}) {
  world.createEntityWithComponents([
    TransformComponent(position: Vector3(n * block / 2, 0.5, n * block / 2)),
    Collider3DComponent(size: Vector3(n * block + 200, 1, n * block + 200)),
    RigidBody3DComponent(bodyType: Body3DType.static, friction: 1),
  ], name: 'Ground');
  world.createEntityWithComponents([
    TransformComponent(),
    TrafficSettings3DComponent(vehicles: [const TrafficVehicleChoice(_prefab)], density: 14, maxCars: maxCars, seed: 3),
  ], name: 'Traffic');
  Vector3 at(int i, int k) => Vector3(i * block, -0.02, k * block);
  // Roads and junctions solid, kerbs and all, a little above the ground.
  List<Component> solid() => [Collider3DComponent(shape: Collider3DShape.matchShape), RigidBody3DComponent(bodyType: Body3DType.static, friction: 1)];
  void street(Vector3 a, Vector3 b) => world.createEntityWithComponents([
    TransformComponent(),
    Spline3DComponent(points: [SplinePoint(position: a), SplinePoint(position: b)], interpolation: SplineInterpolation.linear),
    Road3DComponent(lanesForward: lanes, lanesBackward: lanes),
    ...solid(),
  ], name: 'Street');
  for (var i = 0; i <= n; i++) {
    for (var k = 0; k <= n; k++) {
      world.createEntityWithComponents([TransformComponent(position: at(i, k)), Junction3DComponent(), ...solid()], name: 'Junction $i,$k');
      if (i < n) street(at(i, k), at(i + 1, k));
      if (k < n) street(at(i, k), at(i, k + 1));
    }
  }
  return world.createEntityWithComponents([
    TransformComponent(position: at(1, 1) + Vector3(0, -1, 0)),
    StreamingSourceComponent(),
  ], name: 'Player');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cars spawn round the player, the nearest on physics, and drive the city without crashing', () async {
    final (world, player) = _city();
    world.update(_dt);
    await TrafficKit.ready(world);
    final traffic = world.getSystem<TrafficSystem>()!;
    expect(traffic.network!.junctions.where((j) => j.control == JunctionControl.lights), isNotEmpty);
    var maxPhysics = 0, maxCars = 0;
    var tight = double.infinity;
    var wrecks = 0;
    var drivingOnPhysics = 0;
    var laneSamples = 0, offLane = 0, onGround = 0, onRoad = 0;
    final groundBody = world.findEntityByName('Ground')!.getComponent<RigidBody3DComponent>()!.body;
    final lastPath = <Entity, TrafficPath>{};
    final changedAt = <Entity, int>{};
    final moved = <Entity, double>{};
    for (var i = 0; i < 60 * 60; i++) {
      // The player drives slowly round the middle block.
      final a = i / (60 * 60) * 2 * math.pi;
      player.getComponent<TransformComponent>()!.position.setValues(100 + 50 * math.cos(a), -1, 100 + 50 * math.sin(a));
      world.update(_dt);
      final cars = traffic.cars;
      maxCars = math.max(maxCars, cars.length);
      final onPhysics = cars.where((e) => e.getComponent<TrafficCar3DComponent>()!.car.mode == TrafficDriveMode.physics).toList();
      maxPhysics = math.max(maxPhysics, onPhysics.length);
      for (final e in cars) {
        final c = e.getComponent<TrafficCar3DComponent>()!;
        if (c.wrecked) wrecks++;
        moved[e] = (moved[e] ?? 0) + c.car.speed * _dt;
        if (c.car.mode == TrafficDriveMode.physics && i > 60) {
          final v = e.getComponent<WheeledVehicle3DComponent>()!;
          // What its wheels stand on: the road's and junctions' meshes, not
          // the ground 2 cm below them (a collider facing the wrong way
          // lets the wheels' rays through).
          if (i % 30 == 0) {
            for (final w in v.state.wheels) {
              if (!w.hasContact) continue;
              if (w.contactBody == groundBody) {
                onGround++;
              } else {
                onRoad++;
              }
            }
          }
          if (v.wheelsOnGround == 4 && v.forwardSpeed.abs() > 3) drivingOnPhysics++;
          final path = c.car.path;
          final was = lastPath[e];
          if (was != null && path != null && (identical(was.outer, path) || identical(was.inner, path))) changedAt[e] = i;
          if (path != null) lastPath[e] = path;
          final changing = i - (changedAt[e] ?? -100000) < 60 * 4;
          if (path?.kind == TrafficPathKind.lane && c.car.speed > 3 && !changing && c.car.passing == null) {
            laneSamples++;
            if (c.car.lateral.abs() > 1.0) offLane++;
          }
        }
      }
      if (i % 10 == 0) {
        for (var x = 0; x < onPhysics.length; x++) {
          for (var y = x + 1; y < onPhysics.length; y++) {
            final p = onPhysics[x].getComponent<TransformComponent>()!.position;
            final q = onPhysics[y].getComponent<TransformComponent>()!.position;
            tight = math.min(tight, p.distanceTo(q));
          }
        }
      }
    }
    expect(maxCars, greaterThanOrEqualTo(15), reason: 'spawned round the player');
    expect(maxCars, lessThanOrEqualTo(24));
    expect(maxPhysics, inInclusiveRange(2, 10), reason: 'the nearest on physics, no more than the cap');
    expect(wrecks, 0, reason: 'no physics car left its lane');
    expect(tight, greaterThan(2.4), reason: 'no two physics cars met');
    expect(drivingOnPhysics, greaterThan(600), reason: 'physics cars drove on their wheels');
    expect(onGround, lessThan(onRoad * 0.02 + 1), reason: 'wheels on the road ($onRoad), not the ground under it ($onGround)');
    // Over a metre off its lane's middle only while changing lanes.
    // (2.5% here: just out of turns, as a car straightens.)
    expect(offLane / laneSamples, lessThan(0.04), reason: 'physics cars held their lanes');
    // ignore: avoid_print
    print('cars up to $maxCars, physics up to $maxPhysics, closest physics pair ${tight.toStringAsFixed(2)} m, '
        'off their lane ${(offLane / laneSamples * 100).toStringAsFixed(1)}% of the time');
    final driven = moved.values.where((m) => m > 50).length;
    expect(driven, greaterThan(10), reason: 'cars drove on');
  });

  test('a car switches to physics and back without a jump', () async {
    final (world, player) = _city(maxCars: 8);
    world.update(_dt);
    await TrafficKit.ready(world);
    final traffic = world.getSystem<TrafficSystem>()!;
    // Let cars spawn, then stand the player far off so all go to rails.
    for (var i = 0; i < 60 * 3; i++) {
      world.update(_dt);
    }
    var switches = 0;
    var worstJump = 0.0;
    final last = <Entity, (Vector3, TrafficDriveMode)>{};
    for (var i = 0; i < 60 * 40; i++) {
      // Walk the player along the middle street and back.
      final t = (i / (60 * 20)) % 2;
      final x = t < 1 ? t * 200 : (2 - t) * 200;
      player.getComponent<TransformComponent>()!.position.setValues(x, -1, 100);
      world.update(_dt);
      for (final e in traffic.cars) {
        final c = e.getComponent<TrafficCar3DComponent>()!;
        final p = Vector3.copy(e.getComponent<TransformComponent>()!.position);
        final before = last[e];
        if (before != null && before.$2 != c.car.mode) {
          switches++;
          // Over one step it moves about speed × dt; a jump is more.
          worstJump = math.max(worstJump, before.$1.distanceTo(p) - c.car.speed * _dt);
        }
        last[e] = (p, c.car.mode);
      }
    }
    expect(switches, greaterThan(4));
    expect(worstJump, lessThan(0.25), reason: 'switching kept the car where it was');
  });

  test('the roads build meshes and colliders; junctions under lights get lamps', () async {
    final (world, _) = _city(n: 1, lanes: 2);
    world.update(_dt);
    final road = world.query(const [Road3DComponent]).first.getComponent<Road3DComponent>()!;
    expect(road.mesh, isNotNull);
    expect(road.mesh!.triangleCount, greaterThan(100));
    expect(road.solidParts, isNotEmpty);
    // Every face wound to face along its normal, as the renderer reads it
    // (its right-handed normal points the way it faces, as the engine's
    // MeshBuilder winds shapes; the flat ones up, -Y). A face wound the
    // other way draws as a back face, lit from below: no sun, so no
    // shadows on it.
    for (final mesh in [road.mesh!, world.query(const [Junction3DComponent]).first.getComponent<Junction3DComponent>()!.mesh!]) {
      var flat = 0;
      for (final part in mesh.parts) {
        final p = part.positions, n = part.normals, ix = part.indices;
        for (var t = 0; t < ix.length; t += 3) {
          final a = ix[t], b = ix[t + 1], c = ix[t + 2];
          final u = Vector3(p[b * 3] - p[a * 3], p[b * 3 + 1] - p[a * 3 + 1], p[b * 3 + 2] - p[a * 3 + 2]);
          final v = Vector3(p[c * 3] - p[a * 3], p[c * 3 + 1] - p[a * 3 + 1], p[c * 3 + 2] - p[a * 3 + 2]);
          final g = u.cross(v);
          expect(g.dot(Vector3(n[a * 3], n[a * 3 + 1], n[a * 3 + 2])), greaterThanOrEqualTo(-1e-9), reason: 'a ${part.color} face wound the wrong way');
          if (n[a * 3 + 1] < -0.99) {
            flat++;
            expect(g.y, lessThanOrEqualTo(1e-9), reason: 'a flat ${part.color} face must face up');
          }
        }
      }
      expect(flat, greaterThan(0));
    }
    // What physics collides with faces up too: a wheel's ground test
    // ignores back faces.
    final solid = road.mesh!.solid;
    var up = 0;
    for (var t = 0; t < solid.indices.length; t += 3) {
      final p = solid.positions, ix = solid.indices;
      final a = ix[t], b = ix[t + 1], c = ix[t + 2];
      final u = Vector3(p[b * 3] - p[a * 3], p[b * 3 + 1] - p[a * 3 + 1], p[b * 3 + 2] - p[a * 3 + 2]);
      final v = Vector3(p[c * 3] - p[a * 3], p[c * 3 + 1] - p[a * 3 + 1], p[c * 3 + 2] - p[a * 3 + 2]);
      final g = u.cross(v);
      if (g.lengthSquared < 1e-12) continue;
      g.normalize();
      if (g.y.abs() > 0.99) {
        expect(g.y, lessThan(0), reason: 'a flat solid face must face up');
        up++;
      }
    }
    expect(up, greaterThan(0));
    final junctions = [for (final e in world.query(const [Junction3DComponent])) e.getComponent<Junction3DComponent>()!];
    // A corner of a 1 x 1 city has two roads: a bend, nothing to signal.
    expect(junctions.every((j) => j.mesh != null), isTrue);
    expect(junctions.every((j) => j.mesh!.lamps.isEmpty), isTrue);
    final (city, _) = _city(n: 2);
    city.update(_dt);
    final middle = city.findEntityByName('Junction 1,1')!.getComponent<Junction3DComponent>()!;
    expect(middle.live!.control, JunctionControl.lights);
    final lamps = middle.mesh!.lamps;
    expect(lamps.where((l) => l.kind == LampKind.signal), hasLength(4 * 2 * 3), reason: 'four roads, two heads each, three lamps');
    expect(lamps.where((l) => l.kind == LampKind.walk), hasLength(4 * 2 * 2), reason: 'four zebras, a walk light at each end, two lamps');
  });

  test('street lamps along a road, lit with the level; cars light up and brake', () async {
    final (world, _) = _city(n: 2, maxCars: 12);
    for (final e in world.query(const [Road3DComponent])) {
      e.getComponent<Road3DComponent>()!.streetLights = 25;
    }
    world.update(_dt);
    await TrafficKit.ready(world);
    final roads = [for (final e in world.query(const [Road3DComponent])) e.getComponent<Road3DComponent>()!];
    final lamps = roads.fold(0, (n, r) => n + r.mesh!.lamps.where((l) => l.kind == LampKind.street).length);
    expect(lamps, greaterThan(roads.length * 2), reason: 'both sides of every road');
    expect(roads.every((r) => !r.lit), isTrue);
    final settings = world.query(const [TrafficSettings3DComponent]).first.getComponent<TrafficSettings3DComponent>()!;
    settings.lightsOn = true;
    var braked = false;
    for (var i = 0; i < 60 * 20; i++) {
      world.update(_dt);
      final cars = world.getSystem<TrafficSystem>()!.cars;
      braked = braked || cars.any((e) => e.getComponent<TrafficCar3DComponent>()!.braking);
    }
    expect(roads.every((r) => r.lit), isTrue, reason: 'lamps lit');
    final cars = [for (final e in world.getSystem<TrafficSystem>()!.cars) e.getComponent<TrafficCar3DComponent>()!];
    expect(cars, isNotEmpty);
    expect(cars.every((c) => c.lightsOn), isTrue);
    expect(braked, isTrue, reason: 'someone braked at the lights');
    expect(cars.first.lightBox.z, closeTo(4.2, 1e-9), reason: 'its lights at its collider');
  });

  test('a road changed while the game runs is built again within half a second, and at once while paused', () async {
    final (world, _) = _city(maxCars: 8);
    world.update(_dt);
    await TrafficKit.ready(world);
    final traffic = world.getSystem<TrafficSystem>()!;
    var net = traffic.network!;
    for (var i = 0; i < 90; i++) {
      world.update(_dt);
    }
    expect(traffic.network, same(net), reason: 'nothing changed');

    final streets = [...world.query(const [Road3DComponent])];
    for (final e in [streets.first, streets.last]) {
      e.getComponent<Road3DComponent>()!.laneWidth += 0.1;
      for (var i = 0; i < 31 && identical(traffic.network, net); i++) {
        world.update(_dt);
      }
      expect(traffic.network, isNot(same(net)), reason: '${e.name} is wider');
      net = traffic.network!;
    }

    // Moved in the very step the world shifts: neither hides the other.
    final junction = world.query(const [Junction3DComponent]).first;
    junction.getComponent<TransformComponent>()!.position.y += 0.01;
    world.floatingOrigin.shift(Vector3(512, 0, 0));
    world.update(0);
    expect(traffic.network, isNot(same(net)));
    net = traffic.network!;
    world.update(0);
    expect(traffic.network, same(net));

    streets.first.getComponent<TransformComponent>()!.eulerY = 0.001;
    world.update(0);
    expect(traffic.network, isNot(same(net)));
    net = traffic.network!;

    streets.last.isActive = false;
    world.update(_dt);
    expect(traffic.network, isNot(same(net)), reason: 'one less: seen the next step');
    expect(traffic.network!.roads, hasLength(net.roads.length - 1));
  });

  test('cars someone destroyed are let go, and a level cleared under the traffic leaves none behind', () async {
    final (world, _) = _city(maxCars: 16);
    world.update(_dt);
    await TrafficKit.ready(world);
    final traffic = world.getSystem<TrafficSystem>()!;
    for (var i = 0; i < 60 * 3; i++) {
      world.update(_dt);
    }
    final gone = traffic.cars.first;
    final car = gone.getComponent<TrafficCar3DComponent>()!.car;
    world.destroyEntity(gone);
    world.update(_dt);
    expect(traffic.cars, isNot(contains(gone)));
    expect(traffic.sim!.cars, isNot(contains(car)));

    // All of them, those kept for spawning again too.
    traffic.clear();
    world.destroyAllEntities();
    world.update(_dt);
    expect(traffic.cars, isEmpty);
    expect(traffic.network!.roads, isEmpty);
    _streets(world);
    for (var i = 0; i < 60 * 3; i++) {
      world.update(_dt);
    }
    expect(traffic.cars, isNotEmpty);
    expect(traffic.cars.every((e) => e.isAlive), isTrue);
  });

  test('a horn is heard when a car is stuck behind a parked van', () async {
    final (world, player) = _city(maxCars: 16);
    world.update(_dt);
    await TrafficKit.ready(world);
    final horns = <TrafficHornEvent>[];
    world.events.on<TrafficHornEvent>(horns.add);
    final traffic = world.getSystem<TrafficSystem>()!;
    // A van parked across a lane of the middle street.
    final lane = traffic.network!.roads
        .firstWhere((r) => (r.startJunction?.centre.distanceTo(Vector3(100, -0.02, 100)) ?? 99) < 0.1 && r.endJunction?.centre.x == 200)
        .forwardLanes
        .first;
    final spot = lane.positionAt(lane.length / 2, Vector3.zero());
    world.createEntityWithComponents([
      TransformComponent(position: spot),
      TrafficObstacle3DComponent(stuck: true),
    ], name: 'Van');
    for (var i = 0; i < 60 * 90 && horns.isEmpty; i++) {
      player.getComponent<TransformComponent>()!.position.setValues(150, -1, 100);
      world.update(_dt);
    }
    expect(horns, isNotEmpty);
  });

  test('the world shifting mid-drive: the same roads and cars, moved back with it, nothing crashes', () async {
    final (world, player) = _city(maxCars: 16);
    world.update(_dt);
    await TrafficKit.ready(world);
    final traffic = world.getSystem<TrafficSystem>()!;
    for (var i = 0; i < 60 * 8; i++) {
      world.update(_dt);
    }
    final net = traffic.network!;
    final lane = net.lanes.first;
    final laneStart = lane.positionAt(0, Vector3.zero());
    final before = {for (final e in traffic.cars) e: Vector3.copy(e.getComponent<TransformComponent>()!.position)};
    expect(before.length, greaterThan(8));
    final by = Vector3(1024, 0, -512);
    world.floatingOrigin.shift(by);
    world.update(_dt);
    expect(identical(traffic.network, net), isTrue, reason: 'not rebuilt: its roads moved with the world');
    final moved = lane.positionAt(0, Vector3.zero());
    expect(moved.x, closeTo(laneStart.x - 1024, 1e-6));
    expect(moved.z, closeTo(laneStart.z + 512, 1e-6));
    for (final MapEntry(key: e, value: was) in before.entries) {
      if (!traffic.cars.contains(e)) continue;
      final now = e.getComponent<TransformComponent>()!.position;
      // One step on from where it was, moved back by the shift.
      expect(now.distanceTo(was - by), lessThan(0.6), reason: '${e.name} kept its place');
    }
    var wrecks = 0;
    for (var i = 0; i < 60 * 20; i++) {
      player.getComponent<TransformComponent>()!.position.setValues(100 - 1024, -1, 100 + 512);
      world.update(_dt);
      wrecks += traffic.cars.where((e) => e.getComponent<TrafficCar3DComponent>()!.wrecked).length;
    }
    expect(wrecks, 0);
    expect(traffic.cars.length, greaterThan(8), reason: 'still round the player');
  });

  test('something another system reports on a lane each step: cars do not drive into it', () async {
    final (world, player) = _city(maxCars: 16);
    world.update(_dt);
    await TrafficKit.ready(world);
    final traffic = world.getSystem<TrafficSystem>()!;
    // A person standing in a lane of the middle street, told each step.
    final lane = traffic.network!.roads.firstWhere((r) => r.forwardLanes.isNotEmpty && r.length > 90).forwardLanes.first;
    final spot = lane.positionAt(lane.length / 2, Vector3.zero());
    final person = Object();
    var closest = double.infinity, behind = 0;
    for (var i = 0; i < 60 * 60; i++) {
      traffic.reportObstacle(person, spot, Vector3.zero());
      player.getComponent<TransformComponent>()!.position.setValues(spot.x, -1, spot.z);
      world.update(_dt);
      for (final e in traffic.cars) {
        final c = e.getComponent<TrafficCar3DComponent>()!;
        if (!identical(c.car.path, lane)) continue;
        final gap = (lane.length / 2 - c.car.s) - c.car.agent.halfLength - 0.4;
        if (gap > 0 && gap < 30) behind++;
        if (c.car.s < lane.length / 2 + 0.4 + c.car.agent.halfLength) closest = math.min(closest, gap);
      }
    }
    // Cars came up behind them, then waited or went round by the next lane.
    expect(behind, greaterThan(0), reason: 'cars came up behind them');
    expect(closest, greaterThan(0.5), reason: 'no car drove into them');
  });
}
