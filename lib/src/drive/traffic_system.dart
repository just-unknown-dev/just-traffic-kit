import 'dart:math' as math;

import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

import '../network/traffic_agent.dart';
import '../network/traffic_network.dart';
import '../network/traffic_path.dart';
import '../network/traffic_route.dart';
import '../render/road_mesh.dart';
import '../roads/traffic_components.dart';
import 'traffic_cars.dart';
import 'traffic_sim.dart';

/// Where the player looks from and which way: traffic spawns where they
/// cannot see it.
typedef TrafficView = ({Vector3 position, Vector3 forward});

/// Runs a level's traffic: builds its [TrafficNetwork] from the roads (again
/// when they change), spawns cars from the [TrafficSettings3DComponent]'s
/// prefabs round the player and lets them go far off, drives them on rails
/// out there and on physics near the player, and keeps them out of each
/// other's and the player's way.
///
/// The player is the first `StreamingSourceComponent`, else [focus]; out of
/// [view] is where cars spawn (and go) unseen.
class TrafficSystem extends System implements OriginShiftListener, MapRouter {
  /// A system at [quality].
  TrafficSystem({this.focus, this.view, this.quality = TrafficQuality.desktop}) {
    priority = SystemPriorities.playerControl;
  }

  /// Where the player is, when no entity streams.
  Vector3? Function()? focus;

  /// Where the player looks from and which way.
  TrafficView? Function()? view;

  /// How much traffic.
  TrafficQuality quality;

  /// How fast a physics traffic car's roll is damped (1/s): a car rocked
  /// on to two wheels (a kerb, a quick swerve) settles at once, as a town
  /// car would, rather than rocking on as a car with little spring travel
  /// left can. Its turning is left alone.
  double rollDamping = 6.0;

  /// The roads, as the traffic drives them; null before the first update.
  TrafficNetwork? get network => _sim?.network;

  /// The rules and the driving.
  TrafficSim? get sim => _sim;

  TrafficSim? _sim;
  final _RoadWatch _roads = _RoadWatch();
  final Map<String, List<Entity>> _pool = {};
  final List<Entity> _cars = [];
  double _tick = 0;
  int _ids = 0;
  bool _filled = false;
  final Vector3 _p = Vector3.zero(), _f = Vector3.zero(), _q = Vector3.zero();
  final Quaternion _rot = Quaternion.identity();

  /// The cars it has spawned and not let go.
  List<Entity> get cars => List.unmodifiable(_cars);

  final Map<Object, ({Vector3 at, Vector3 velocity, double halfLength, double halfWidth, bool stuck, List<TrafficAgent> agents})> _reported = {};
  final Set<Object> _reportedNow = {};

  /// Something traffic must not hit, told for this step by another system
  /// (a person on a crossing, say) under [key]: standing at [at], going
  /// [velocity]. Cars brake for it on every lane and turn it stands in, as
  /// for a [TrafficObstacle3DComponent]. Told again each step it is there;
  /// a step it is not, it is gone.
  void reportObstacle(Object key, Vector3 at, Vector3 velocity, {double halfLength = 0.4, double halfWidth = 0.4, bool stuck = false}) {
    final was = _reported[key];
    _reported[key] = (
      at: Vector3.copy(at),
      velocity: Vector3.copy(velocity),
      halfLength: halfLength,
      halfWidth: halfWidth,
      stuck: stuck,
      agents: was?.agents ?? <TrafficAgent>[],
    );
    _reportedNow.add(key);
  }

  /// Lets every car go (kept for spawning again): a level's traffic
  /// cleared, a teleport.
  void clear() {
    for (final e in [..._cars]) {
      _letGo(e);
    }
    _filled = false;
  }

  @override
  List<Type> get requiredComponents => const [];

  @override
  Iterable<Entity> get entities => const [];

  @override
  void onAddedToWorld() {
    world.floatingOrigin.addListener(this);
    // The map shows the way along these roads, unless the game has a way of
    // its own.
    world.guide.router ??= this;
  }

  /// The quickest way to drive, for the map (`world.guide`); see
  /// [TrafficRouting.route].
  @override
  List<Vector3>? routeBetween(Vector3 from, Vector3 to, {Vector3? going}) => network?.route(from, to, going: going)?.points();

  @override
  void onRemovedFromWorld() {
    world.floatingOrigin.removeListener(this);
    if (identical(world.guide.router, this)) world.guide.router = null;
    for (final e in [..._cars]) {
      _letGo(e, destroy: true);
    }
    for (final list in _pool.values) {
      for (final e in list) {
        if (e.isAlive) world.destroyEntity(e);
      }
    }
    _pool.clear();
  }

  @override
  void onOriginShift(Vector3 by) {
    // Its roads moved with the world: the same network still.
    _sim?.network.shift(by);
    _roads.shift(by);
  }

  TrafficSettings3DComponent? get _settings {
    for (final e in world.query(const [TrafficSettings3DComponent])) {
      return e.getComponent<TrafficSettings3DComponent>();
    }
    return null;
  }

  /// Where the player is now.
  Vector3? get player {
    for (final e in world.query(const [StreamingSourceComponent, TransformComponent])) {
      if (!e.getComponent<StreamingSourceComponent>()!.enabled || !e.isActiveInHierarchy) continue;
      return e.getComponent<TransformComponent>()!.position;
    }
    return focus?.call() ?? view?.call()?.position;
  }

  @override
  void update(double deltaTime) {
    _forgetDestroyed();
    if (_roads.changed(world, paused: deltaTime <= 0) || _sim == null) {
      final g = TrafficNetwork.gather(world);
      for (final e in [..._cars]) {
        _letGo(e);
      }
      final settings = _settings;
      final net = TrafficNetwork.build(roads: g.roads, junctions: g.junctions, side: g.side)..key = g.key;
      _sim = TrafficSim(net, random: math.Random(settings?.seed ?? 1))..onHorn = _honk;
      world.guide.refresh();
      _filled = false;
      _buildMeshes(net);
    }
    final sim = _sim!;
    _lights();
    // Paused (the editor while authoring): the roads only.
    if (deltaTime <= 0) return;
    _placeObstacles(sim);
    for (final e in _cars) {
      final c = e.getComponent<TrafficCar3DComponent>()!;
      if (c.car.mode == TrafficDriveMode.physics) _track(sim, e, c);
    }
    sim.step(deltaTime);
    var lit = false;
    for (final e in _cars) {
      final c = e.getComponent<TrafficCar3DComponent>()!;
      if (c.car.mode == TrafficDriveMode.rails) {
        _placeOnRails(sim, e, c, deltaTime);
      } else {
        _drive(sim, e, c, deltaTime);
      }
      c
        ..lightsOn = _lightsOn
        // Braking more than a lift off the throttle: its brake lights.
        ..braking = c.car.braking > 1.2 || (c.car.speed < 0.3 && !c.wrecked && c.car.braking > 0);
      lit = lit || c.lightsOn || c.braking;
    }
    // The cars' lights drawn again: they moved (a player's car too, while
    // the street's lights are on).
    final settings = _settings;
    lit = lit || _lightsOn;
    if (settings != null && (lit || _litBefore)) settings.lightsRevision++;
    _litBefore = lit;
    _tick -= deltaTime;
    if (_tick <= 0) {
      _tick = 0.2;
      _manage(sim);
    }
  }

  /// Lets go of cars whose entities someone destroyed: a wreck a game took
  /// away, a level cleared.
  void _forgetDestroyed() {
    if (_cars.every(_isAlive)) return;
    _cars.removeWhere((e) => !e.isAlive);
    final sim = _sim;
    if (sim == null) return;
    for (final car in [...sim.cars]) {
      if (!(car.entity?.isAlive ?? true)) sim.remove(car);
    }
  }

  static bool _isAlive(Entity e) => e.isAlive;

  bool _lightsOn = false, _litBefore = false;

  /// The level's lights, on or off: its roads' street lamps follow
  /// [TrafficSettings3DComponent.lightsOn].
  void _lights() {
    final on = _settings?.lightsOn ?? false;
    if (on == _lightsOn) return;
    _lightsOn = on;
    for (final e in world.query(const [Road3DComponent])) {
      e.getComponent<Road3DComponent>()!.lit = on;
    }
  }

  /// Each road's and junction's meshes, in its entity's space.
  void _buildMeshes(TrafficNetwork net) {
    final inverse = Matrix4.identity();
    Matrix4 toLocal(Entity? e) {
      final t = e?.getComponent<TransformComponent>();
      if (t == null) return Matrix4.identity();
      t.localToWorldInto(inverse);
      return Matrix4.copy(inverse)..invert();
    }

    final built = <Object>{};
    for (final r in net.roads) {
      r.comp
        ..mesh = RoadMeshes.road(net, r, toLocal(r.entity))
        ..lit = _lightsOn;
      built.add(r.comp);
    }
    for (final j in net.junctions) {
      final comp = j.comp;
      if (comp == null) continue;
      comp
        ..mesh = RoadMeshes.junction(net, j, toLocal(j.entity))
        ..live = j;
      built.add(comp);
    }
    // Roads and junctions out of the network (too short, inactive) draw
    // nothing.
    for (final e in world.query(const [Road3DComponent])) {
      final c = e.getComponent<Road3DComponent>()!;
      if (!built.contains(c)) c.mesh = null;
    }
    for (final e in world.query(const [Junction3DComponent])) {
      final c = e.getComponent<Junction3DComponent>()!;
      if (!built.contains(c)) {
        c
          ..mesh = null
          ..live = null;
      }
    }
  }

  // ── Obstacles ──────────────────────────────────────────────────────────

  void _placeObstacles(TrafficSim sim) {
    sim.obstacles.clear();
    for (final e in world.query(const [TrafficObstacle3DComponent, TransformComponent])) {
      final o = e.getComponent<TrafficObstacle3DComponent>()!;
      if (!o.enabled || !e.isActiveInHierarchy) continue;
      final t = e.getComponent<TransformComponent>()!;
      final body = e.getComponent<RigidBody3DComponent>();
      final velocity = body != null ? body.linearVelocity : (t.position - t.prevPosition) * 60;
      _standIn(sim, o.agents, t.position, velocity, o.halfLength, o.halfWidth, o.stuck);
    }
    for (final e in _cars) {
      final c = e.getComponent<TrafficCar3DComponent>()!;
      if (!c.wrecked) continue;
      final t = e.getComponent<TransformComponent>()!;
      _standIn(sim, c.wreckAgents, t.position, Vector3.zero(), c.car.agent.halfLength, c.car.agent.halfWidth, true);
    }
    // What other systems told this step; what they did not is gone.
    _reported.removeWhere((key, _) => !_reportedNow.contains(key));
    for (final o in _reported.values) {
      _standIn(sim, o.agents, o.at, o.velocity, o.halfLength, o.halfWidth, o.stuck);
    }
    _reportedNow.clear();
  }

  /// Puts agents for something at [at] on each path it stands in.
  void _standIn(TrafficSim sim, List<TrafficAgent> agents, Vector3 at, Vector3 velocity, double halfLength, double halfWidth, bool stuck) {
    var used = 0;
    final reach = math.max(halfLength, halfWidth);
    for (final p in sim.network.pathsNear(at.x, at.z, reach + 4)) {
      final n = p.nearest(at);
      // Beside it, not past one of its ends.
      p.positionAt(n.distance, _q);
      if (_level(_q, at) > p.width / 2 + reach) continue;
      final a = used < agents.length ? agents[used] : (TrafficAgent(halfLength: halfLength, halfWidth: halfWidth, obstacle: true)..stuck = stuck);
      if (used >= agents.length) agents.add(a);
      used++;
      p.tangentAt(n.distance, _f);
      a
        ..path = p
        ..s = n.distance
        ..v = velocity.dot(_f)
        ..halfLength = halfLength
        ..halfWidth = halfWidth
        ..stuck = stuck;
      sim.obstacles.add(a);
    }
    for (var i = used; i < agents.length; i++) {
      agents[i].path = null;
    }
  }

  // ── Spawning ───────────────────────────────────────────────────────────

  void _manage(TrafficSim sim) {
    final settings = _settings;
    final at = player;
    if (settings == null || at == null) return;
    final maxCars = settings.maxCars > 0 ? settings.maxCars : quality.maxCars;
    final radius = settings.spawnRadius > 0 ? settings.spawnRadius : quality.spawnRadius;
    final physicsRadius = settings.physicsRadius > 0 ? settings.physicsRadius : quality.physicsRadius;
    final eye = view?.call();
    // Let go of cars far off, finished or wrecked out of sight.
    for (final e in [..._cars]) {
      final c = e.getComponent<TrafficCar3DComponent>()!;
      final pos = e.getComponent<TransformComponent>()!.position;
      final d = _level(pos, at);
      final seen = _seen(eye, pos, radius);
      if (c.wrecked) c.wreckedFor += 0.2;
      final go = switch (c.car.mode) {
        _ when c.car.finished => !seen || d > 60,
        _ when c.wrecked => (d > 60 && !seen) || (c.wreckedFor > 90 && !seen),
        TrafficDriveMode.rails => d > radius * 1.15,
        TrafficDriveMode.physics => d > radius * 1.25 && !seen,
      };
      if (go) _letGo(e);
    }
    // Rails or physics: the nearest few on physics.
    final byDistance = [..._cars]..sort((a, b) => _level(a.getComponent<TransformComponent>()!.position, at).compareTo(_level(b.getComponent<TransformComponent>()!.position, at)));
    var physics = 0;
    for (final e in byDistance) {
      final c = e.getComponent<TrafficCar3DComponent>()!;
      final d = _level(e.getComponent<TransformComponent>()!.position, at);
      if (c.car.mode == TrafficDriveMode.physics) {
        if (c.wrecked) {
          physics++;
          continue;
        }
        if ((d > physicsRadius * 1.25 || physics >= quality.maxPhysicsCars) && _toRails(sim, e, c)) continue;
        physics++;
      } else if (d < physicsRadius && physics < quality.maxPhysicsCars) {
        _toPhysics(e, c);
        physics++;
      }
    }
    if (!settings.enabled || settings.vehicles.isEmpty) return;
    // Spawn up to the density round the player.
    final lanes = [
      for (final p in sim.network.pathsNear(at.x, at.z, radius))
        if (p.kind == TrafficPathKind.lane && p.length > 25) p,
    ];
    var laneLength = 0.0;
    for (final l in lanes) {
      laneLength += l.length;
    }
    final want = math.min(maxCars, (settings.density * laneLength / 1000).round());
    var budget = _filled ? 2 : want;
    var tries = budget * 6;
    while (_cars.length < want && budget > 0 && tries-- > 0 && lanes.isNotEmpty) {
      final lane = lanes[sim.random.nextInt(lanes.length)];
      final s = 6 + sim.random.nextDouble() * math.max(1, lane.stopLine - 16);
      lane.positionAt(s, _p);
      final d = _level(_p, at);
      if (d > radius) continue;
      if (_filled && (d < radius * 0.55 || _seen(eye, _p, radius))) continue;
      if (!_filled && d < 12) continue;
      if (_crowded(sim, lane, s)) continue;
      if (_spawn(sim, settings, lane, s) != null) budget--;
    }
    // Filled once cars came (not while their prefabs are still read).
    if (_cars.isNotEmpty || want == 0) _filled = true;
  }

  /// Whether the player may see [at]: near, or ahead within reach. With no
  /// view, nothing is seen (cars then come and go by distance alone).
  bool _seen(TrafficView? eye, Vector3 at, double radius) {
    if (eye == null) return false;
    final dx = at.x - eye.position.x, dz = at.z - eye.position.z;
    final d = math.sqrt(dx * dx + dz * dz);
    if (d < 25) return true;
    final f = eye.forward;
    final fl = math.sqrt(f.x * f.x + f.z * f.z);
    if (fl < 1e-6) return true;
    return (dx * f.x + dz * f.z) / (d * fl) > 0.45 && d < radius * 0.95;
  }

  bool _crowded(TrafficSim sim, TrafficPath lane, double s) {
    for (final c in sim.cars) {
      if (identical(c.path, lane) && (c.s - s).abs() < 18) return true;
    }
    for (final o in sim.obstacles) {
      if (identical(o.path, lane) && (o.s - s).abs() < 18) return true;
    }
    return false;
  }

  /// Spawns a car on [lane] at [s]: from the pool, or made from a prefab.
  Entity? _spawn(TrafficSim sim, TrafficSettings3DComponent settings, TrafficPath lane, double s) {
    final prefab = _pickPrefab(sim, settings);
    if (prefab == null) return null;
    final library = world.context.prefabLibrary;
    Entity? e;
    final pooled = _pool[prefab]?..removeWhere((e) => !e.isAlive);
    if (pooled != null && pooled.isNotEmpty) {
      e = pooled.removeLast();
      e.isActive = true;
    } else {
      if (library.loaded(prefab) == null) {
        if (library.errorOf(prefab) == null) library.load(prefab).ignore();
        return null;
      }
      e = library.instantiate(world, prefab, name: 'Traffic ${_ids + 1}');
      _setUp(sim, e, prefab);
    }
    final c = e.getComponent<TrafficCar3DComponent>()!;
    c
      ..wrecked = false
      ..wreckedFor = 0;
    c.car.mode = TrafficDriveMode.rails;
    final speed = math.min(lane.speedLimit * c.car.style.speedFactor, lane.curveSpeedAt(s)) * 0.8;
    sim.place(c.car, lane, s, speed);
    _placeOnRails(sim, e, c, 0, settle: true);
    _cars.add(e);
    return e;
  }

  String? _pickPrefab(TrafficSim sim, TrafficSettings3DComponent settings) {
    final total = settings.vehicles.fold(0.0, (a, v) => a + math.max(0, v.weight));
    if (total <= 0) return null;
    var pick = sim.random.nextDouble() * total;
    for (final v in settings.vehicles) {
      pick -= math.max(0, v.weight);
      if (pick <= 0) return v.prefab;
    }
    return settings.vehicles.last.prefab;
  }

  /// A car just made from [prefab]: on rails (its body and collider kept
  /// aside), its wheels found, its size read from its collider.
  void _setUp(TrafficSim sim, Entity e, String prefab) {
    final t = e.getComponent<TransformComponent>()!;
    final collider = e.getComponent<Collider3DComponent>();
    final body = e.getComponent<RigidBody3DComponent>();
    final vehicle = e.getComponent<WheeledVehicle3DComponent>();
    var halfLength = 2.2, halfWidth = 0.95;
    if (collider != null) {
      halfLength = collider.size.z * t.scale.z.abs() / 2;
      halfWidth = collider.size.x * t.scale.x.abs() / 2;
    }
    final car = TrafficCar(entity: e, halfLength: halfLength, halfWidth: halfWidth, style: TrafficDriverStyle.random(sim.random), id: _ids++);
    final c = TrafficCar3DComponent(car, prefab)
      ..body = body
      ..collider = collider;
    if (collider != null) {
      // Its lights at its body's ends.
      c.lightBox.setFrom(collider.size);
      c.lightBoxAt.setFrom(collider.offset);
    }
    if (vehicle != null) {
      // Where its wheels hang at rest on their springs: below their mounts
      // by their full travel less the sag of its weight (g / ω²).
      final omega = 2 * math.pi * vehicle.suspensionFrequency;
      final sag = math.min(9.81 / (omega * omega), vehicle.suspensionMaxLength - vehicle.suspensionMinLength);
      final hang = vehicle.suspensionMaxLength - sag;
      c
        ..wheelRadius = vehicle.frontWheelRadius
        ..wheelbase = (vehicle.rearWheel.z - vehicle.frontWheel.z).abs()
        ..rearAxle = vehicle.rearWheel.z
        ..maxSteer = vehicle.maxSteerAngle
        ..frontHang = vehicle.frontWheel.y + hang
        ..rearHang = vehicle.rearWheel.y + hang
        // Its origin above the road at rest (+Y down: negative is up).
        ..restLift = (vehicle.frontWheel.y + vehicle.rearWheel.y) / 2 + hang + (vehicle.frontWheelRadius + vehicle.rearWheelRadius) / 2;
    }
    if (body != null) e.removeComponent<RigidBody3DComponent>();
    if (collider != null) e.removeComponent<Collider3DComponent>();
    final children = e.getComponent<ChildrenComponent>();
    if (children != null) {
      for (final id in children.childIds) {
        final w = world.getEntity(id);
        final wheel = w?.getComponent<VehicleWheel3DComponent>();
        final parent = w?.getComponent<ParentComponent>();
        if (w == null || wheel == null || parent == null) continue;
        c.wheels.add((entity: w, wheel: wheel.wheel, rest: Vector3.copy(parent.localPosition)));
      }
    }
    e.addComponent(c);
  }

  void _letGo(Entity e, {bool destroy = false}) {
    final c = e.getComponent<TrafficCar3DComponent>();
    _cars.remove(e);
    if (c == null) return;
    _sim?.remove(c.car);
    if (c.car.mode == TrafficDriveMode.physics) _bodyOff(e, c);
    c.car.mode = TrafficDriveMode.rails;
    for (final a in c.wreckAgents) {
      a.path = null;
    }
    if (destroy || !e.isAlive) {
      if (e.isAlive) world.destroyEntity(e);
      return;
    }
    e.isActive = false;
    (_pool[c.prefab] ??= []).add(e);
  }

  // ── Rails ──────────────────────────────────────────────────────────────

  void _placeOnRails(TrafficSim sim, Entity e, TrafficCar3DComponent c, double dt, {bool settle = false}) {
    final t = e.getComponent<TransformComponent>()!;
    sim.poseOf(c.car, _p, _f, wheelbase: c.wheelbase);
    if (!settle) t.capturePrevious();
    // At the height its springs hold it, so physics takes it on without a
    // hop.
    t.position.setValues(_p.x, _p.y - c.restLift, _p.z);
    _face(_f, _rot);
    t.setRotation(_rot);
    if (settle) t.settlePrevious();
    // The wheels: rolling, the front ones turned for the bend.
    c.wheelSpin = (c.wheelSpin + c.car.speed * dt / math.max(c.wheelRadius, 0.05)) % (2 * math.pi);
    final ahead = Vector3.zero();
    sim.pointAhead(c.car, c.wheelbase * 1.5 + 2, ahead);
    final steer = _steerTowards(t, ahead, c.wheelbase * 1.5 + 2, c.wheelbase).clamp(-c.maxSteer, c.maxSteer);
    for (final w in c.wheels) {
      final parent = w.entity.getComponent<ParentComponent>();
      if (parent == null) continue;
      // Hanging on their springs at rest (in the car's own units).
      parent.localPosition
        ..setFrom(w.rest)
        ..y = (w.wheel < 2 ? c.frontHang : c.rearHang) / t.scale.y;
      parent.localRotation
        ..x = -c.wheelSpin
        ..y = w.wheel < 2 ? -steer : 0
        ..z = 0;
      parent.needsLocal = false;
    }
  }

  /// The rotation turning a car (facing -Z, +Y down) to face [forward],
  /// level across.
  static void _face(Vector3 forward, Quaternion out) {
    // Right = forward × up (up is -Y); true up = right × forward.
    final fx = forward.x, fy = forward.y, fz = forward.z;
    var rx = fz, ry = 0.0, rz = -fx; // forward × (0, -1, 0)
    final rl = math.sqrt(rx * rx + rz * rz);
    if (rl < 1e-9) {
      rx = -1;
      rz = 0;
    } else {
      rx /= rl;
      rz /= rl;
    }
    final ux = ry * fz - rz * fy, uy = rz * fx - rx * fz, uz = rx * fy - ry * fx;
    // Columns: X (its left) = -right, Y (its down) = -up, Z (its back) = -forward.
    out.setFromRotationElements(-rx, -ux, -fx, -ry, -uy, -fy, -rz, -uz, -fz);
    out.normalize();
  }

  /// The steering angle (radians, positive right) that takes a car with
  /// [wheelbase] at [t] through [target], [lookahead] ahead (pure pursuit),
  /// measured from [from] metres behind its origin (its rear axle, where
  /// the formula holds).
  double _steerTowards(TransformComponent t, Vector3 target, double lookahead, double wheelbase, {double from = 0}) {
    t.rotationInto(_rot);
    _q.setValues(0, 0, -1);
    _rot.rotate(_q); // forward
    final fx = _q.x, fz = _q.z;
    final dx = target.x - (t.position.x - fx * from), dz = target.z - (t.position.z - fz * from);
    // Right of forward: (fz, -fx) level.
    final side = dx * fz + dz * -fx;
    final ahead = dx * fx + dz * fz;
    final alpha = math.atan2(side, math.max(ahead, 0.1));
    return math.atan(2 * wheelbase * math.sin(alpha) / math.max(lookahead, 1));
  }

  // ── Physics ────────────────────────────────────────────────────────────

  void _toPhysics(Entity e, TrafficCar3DComponent c) {
    final body = c.body, collider = c.collider;
    if (body == null || collider == null) return;
    final t = e.getComponent<TransformComponent>()!;
    t.rotationInto(_rot);
    _q.setValues(0, 0, -1);
    _rot.rotate(_q);
    body.initialVelocity.setFrom(_q * c.car.speed);
    body.initialAngularVelocity.setZero();
    e
      ..addComponent(collider)
      ..addComponent(body);
    c.car.mode = TrafficDriveMode.physics;
  }

  /// Back on rails, when it is on its lane and facing along it.
  bool _toRails(TrafficSim sim, Entity e, TrafficCar3DComponent c) {
    final t = e.getComponent<TransformComponent>()!;
    final path = c.car.path;
    if (path == null) return false;
    final n = path.nearest(t.position, from: math.max(0, c.car.s - 15), to: c.car.s + 15);
    path.tangentAt(n.distance, _f);
    t.rotationInto(_rot);
    _q.setValues(0, 0, -1);
    _rot.rotate(_q);
    final upright = _uprightness(_rot) > 0.8;
    if (n.side.abs() > 1.5 || _q.dot(_f) < 0.9 || !upright) return false;
    _bodyOff(e, c);
    c.car
      ..agent.s = n.distance
      ..lateral = n.side
      ..lateralTarget = 0
      ..mode = TrafficDriveMode.rails;
    return true;
  }

  double _uprightness(Quaternion q) {
    _p.setValues(0, -1, 0);
    q.rotate(_p);
    return -_p.y;
  }

  void _bodyOff(Entity e, TrafficCar3DComponent c) {
    if (e.hasComponent<RigidBody3DComponent>()) e.removeComponent<RigidBody3DComponent>();
    if (e.hasComponent<Collider3DComponent>()) e.removeComponent<Collider3DComponent>();
  }

  /// A physics car's place on its way, from its body.
  void _track(TrafficSim sim, Entity e, TrafficCar3DComponent c) {
    final car = c.car;
    final path = car.path;
    if (path == null) return;
    final t = e.getComponent<TransformComponent>()!;
    final body = e.getComponent<RigidBody3DComponent>();
    final n = path.nearest(t.position, from: math.max(0, car.s - 12), to: car.s + 12);
    car.agent.s = n.distance;
    // Past its end: on along its way.
    if (n.distance >= path.length - 0.05) {
      car.agent.s = path.length + 0.1;
      sim.advance(car);
      final next = car.path!;
      car.agent.s = next.nearest(t.position, to: 12).distance;
    }
    car.path!.tangentAt(car.s, _f);
    car.agent.v = body == null ? car.speed : math.max(0.0, body.linearVelocity.dot(_f));
    car.lateral = n.side;
    t.rotationInto(_rot);
    _q.setValues(0, 0, -1);
    _rot.rotate(_q);
    // Wrecked: rolled, turned round on its way, or off every lane and turn
    // round it (a lane change puts it a lane off its new lane for a moment:
    // that is not off the road).
    final rolled = _uprightness(_rot) < 0.5;
    final turned = _q.dot(_f) < 0.2;
    final off = n.side.abs() > 3.5 && !_onSomePath(sim, t.position);
    if (!c.wrecked && (rolled || turned || off)) {
      c.wrecked = true;
      car.agent.stuck = true;
      // Off the roads: it is an obstacle now, not a car on a lane.
      sim.remove(car);
    }
  }

  /// Whether [at] is within a lane or turn (and a little to spare).
  bool _onSomePath(TrafficSim sim, Vector3 at) {
    for (final p in sim.network.pathsNear(at.x, at.z, 6)) {
      final n = p.nearest(at);
      p.positionAt(n.distance, _p);
      if (_level(_p, at) < p.width / 2 + 1.5) return true;
    }
    return false;
  }

  /// Steers, throttles and brakes a physics car after its driver's wishes.
  void _drive(TrafficSim sim, Entity e, TrafficCar3DComponent c, double dt) {
    final vehicle = e.getComponent<WheeledVehicle3DComponent>();
    if (vehicle == null) return;
    if (c.wrecked || c.car.path == null) {
      vehicle
        ..throttle = 0
        ..steering = 0
        ..brake = 1
        ..handBrake = 1;
      return;
    }
    final car = c.car;
    final t = e.getComponent<TransformComponent>()!;
    final v = car.speed;
    // Looking close keeps it from cutting corners on to the kerb; further
    // at speed keeps it steady. Pursued from its rear axle, which the
    // formula steers: from its middle it cut every turn (0.7 m into a
    // right turn), its back swinging in, a long car's on to the kerb.
    final look = (2.5 + v * 0.45).clamp(3.5, 14.0);
    sim.pointAhead(car, look - c.rearAxle, _p);
    final steer = _steerTowards(t, _p, look, c.wheelbase, from: c.rearAxle);
    final want = math.max(0.0, v + car.accel * 0.8);
    final err = want - v;
    var throttle = 0.0, brake = 0.0;
    // Held still at a line or behind a car, not creeping on and off.
    if ((want < 0.5 && v < 1.0) || car.stopAt - car.s < 0.4) {
      brake = 1;
    } else if (err > 0) {
      throttle = (0.15 + err * 0.4).clamp(0.0, 1.0);
    } else {
      brake = (-err * 0.35 + (car.accel < -2 ? 0.25 : 0)).clamp(0.0, 1.0);
    }
    vehicle
      ..throttle = throttle
      ..brake = brake
      ..handBrake = 0
      ..steering = (steer / math.max(c.maxSteer, 0.1)).clamp(-1.0, 1.0);
    // Its roll damped: a torque against its spin about its length.
    final body = e.getComponent<RigidBody3DComponent>();
    if (body != null && rollDamping > 0) {
      t.rotationInto(_rot);
      _q.setValues(0, 0, -1);
      _rot.rotate(_q);
      final rollRate = body.angularVelocity.dot(_q);
      // About its length, a car's inertia is roughly its mass × 0.45 m².
      final inertia = math.max(body.mass, 500.0) * 0.45;
      body.addTorque(_q * (-rollRate * rollDamping * inertia));
    }
  }

  // ── Horns ──────────────────────────────────────────────────────────────

  void _honk(TrafficCar car) {
    final e = car.entity;
    if (e == null || !e.isAlive) return;
    final at = Vector3.copy(e.getComponent<TransformComponent>()!.position);
    world.events.fire(TrafficHornEvent(e, at));
    final sound = _settings?.hornSound ?? '';
    if (sound.isNotEmpty) {
      world.getSystem<AudioSystem>()?.playOneShot(sound, position: at, spatial: const Audio3DSettings(minDistance: 6, maxDistance: 120));
    }
  }

  static double _level(Vector3 a, Vector3 b) {
    final dx = a.x - b.x, dz = a.z - b.z;
    return math.sqrt(dx * dx + dz * dz);
  }

}

/// Watches a world's roads and junctions for changes, a few each step:
/// a street edited while the game runs is seen within half a second, and at
/// once while it is paused (an editor's work).
final class _RoadWatch {
  /// How many steps looking at every road takes.
  static const int _steps = 30;

  static const List<List<Type>> _queries = [
    [Road3DComponent, Spline3DComponent, TransformComponent],
    [Junction3DComponent, TransformComponent],
  ];

  final List<_Seen> _seen = [];
  DrivingSide? _side;
  int _at = 0, _version = -1;

  /// The roads moved with the world, by [by]: nothing changed.
  void shift(Vector3 by) {
    for (final s in _seen) {
      s
        ..x -= by.x
        ..y -= by.y
        ..z -= by.z;
    }
  }

  /// Whether [world]'s roads changed since they were last taken in; they
  /// are again when so.
  bool changed(World world, {required bool paused}) {
    // One come, gone, switched on or off.
    var version = 0;
    for (final q in _queries) {
      version = math.max(version, world.queryVersion(q));
    }
    if (version == _version && _sideOf(world) == _side && !_differs(all: paused)) return false;
    _version = version;
    _side = _sideOf(world);
    _at = 0;
    _seen.clear();
    for (final q in _queries) {
      for (final e in world.query(q)) {
        _seen.add(_Seen(e));
      }
    }
    return true;
  }

  bool _differs({required bool all}) {
    if (_seen.isEmpty) return false;
    final looks = all ? _seen.length : math.min(_seen.length, _seen.length ~/ _steps + 1);
    for (var i = 0; i < looks; i++) {
      if (_at >= _seen.length) _at = 0;
      if (_seen[_at++].differs) return true;
    }
    return false;
  }

  static DrivingSide _sideOf(World world) {
    for (final e in world.query(const [TrafficSettings3DComponent])) {
      return e.getComponent<TrafficSettings3DComponent>()!.drivingSide;
    }
    return DrivingSide.right;
  }
}

/// A road or a junction as it was when last taken in.
final class _Seen {
  _Seen(this.entity) : key = _keyOf(entity) {
    final t = entity.getComponent<TransformComponent>()!;
    x = t.position.x;
    y = t.position.y;
    z = t.position.z;
  }

  final Entity entity;
  final Object key;
  double x = 0, y = 0, z = 0;

  bool get differs {
    final t = entity.getComponent<TransformComponent>();
    if (t == null) return true;
    final p = t.position;
    return p.x != x || p.y != y || p.z != z || _keyOf(entity) != key;
  }

  /// All that makes it what it is, but where it stands.
  static Object _keyOf(Entity e) {
    final t = e.getComponent<TransformComponent>()!;
    final road = e.getComponent<Road3DComponent>();
    // A junction's turn and scale change nothing of its roads.
    if (road == null) return e.getComponent<Junction3DComponent>()?.junctionKey ?? 0;
    return (road.roadKey, e.getComponent<Spline3DComponent>()?.shapeKey, t.eulerX, t.eulerY, t.angle, t.scale.x, t.scale.y, t.scale.z);
  }
}
