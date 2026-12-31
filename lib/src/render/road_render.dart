import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

import '../drive/traffic_cars.dart';
import '../drive/traffic_system.dart';
import '../network/traffic_signals.dart';
import '../roads/traffic_components.dart';
import 'road_mesh.dart';

/// Plain materials by colour, made on one renderer's device: one set for
/// all the kit draws there, so a road and a junction can share a material.
final class _Materials {
  static final Expando<_Materials> _on = Expando();

  final Map<int, GpuMaterial> _byKey = {};

  static GpuMaterial of(RenderProviderContext context, Color color, {double emissive = 0}) =>
      (_on[context.uploader] ??= _Materials())._of(context, color, emissive);

  GpuMaterial _of(RenderProviderContext context, Color color, double emissive) {
    final key = color.toARGB32() ^ (emissive > 0 ? 0x5A5A5A5A ^ (emissive * 16).round() : 0);
    return _byKey[key] ??= context.uploader.material(_data(color, emissive));
  }

  static Material3DData _data(Color color, double emissive) {
    final (r, g, b) = LinearColor.of(color);
    return Material3DData(
      baseColor: (r, g, b, 1),
      metallic: 0,
      roughness: 0.9,
      doubleSided: true,
      emissive: (r * emissive, g * emissive, b * emissive),
    );
  }
}

/// [parts] as one mesh, each part's colour in its vertices: a road drawn in
/// one call, not one a colour.
PrimitiveData _merged(List<RoadMeshPart> parts) {
  var vertices = 0, indices = 0;
  for (final p in parts) {
    vertices += p.vertexCount;
    indices += p.triangleCount * 3;
  }
  final positions = Float32List(vertices * 3), normals = Float32List(vertices * 3);
  final uvs = Float32List(vertices * 2);
  final index = Uint32List(indices);
  var v = 0, i = 0;
  for (final p in parts) {
    positions.setAll(v * 3, p.positions);
    normals.setAll(v * 3, p.normals);
    uvs.setAll(v * 2, p.uvs);
    for (final k in p.indices) {
      index[i++] = v + k;
    }
    v += p.vertexCount;
  }
  final out = Shape3DMesh(positions: positions, normals: normals, uvs: uvs, indices: index).toPrimitive();
  v = 0;
  for (final p in parts) {
    final (r, g, b) = LinearColor.of(p.color);
    for (var k = 0; k < p.vertexCount; k++, v++) {
      // Position, normal, tangent and texture coordinates come before it.
      final o = v * kVertexFloats + 12;
      out.vertices
        ..[o] = r
        ..[o + 1] = g
        ..[o + 2] = b;
    }
  }
  return out;
}

/// A unit square facing +Z, made once a renderer's device.
final class _Lamp {
  GpuPrimitive? _quad;
  ModelUploader? _on;

  GpuPrimitive of(RenderProviderContext context) {
    if (_quad != null && identical(_on, context.uploader)) return _quad!;
    _on = context.uploader;
    return _quad = context.uploader.uploadPrimitive(
      Shape3DMesh(
        positions: Float32List.fromList([-0.5, -0.5, 0, 0.5, -0.5, 0, 0.5, 0.5, 0, -0.5, 0.5, 0]),
        normals: Float32List.fromList([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]),
        uvs: Float32List.fromList([0, 0, 1, 0, 1, 1, 0, 1]),
        // Its front towards +Z: its right-handed normal +Z, as the
        // engine's MeshBuilder winds a face.
        indices: Uint32List.fromList([0, 1, 2, 0, 2, 3]),
      ).toPrimitive(),
    );
  }
}

/// One mesh of a road's or junction's still parts: its material's colour
/// and glow, whether it casts shadows, and when it is too small to draw.
typedef _Piece = ({GpuPrimitive primitive, Color color, double emissive, bool shadows, ProvidedLod? lod});

/// How far off posts are drawn, metres: as far as their lamps, where one is
/// a fraction of a pixel across.
const double _postReach = 500;

/// Draws [primitive]'s posts as far as [_postReach] in a view 60 degrees
/// high; a narrower one (a scope) sees them further off.
ProvidedLod _posts(GpuPrimitive primitive) {
  final size = primitive.bounds.max - primitive.bounds.min;
  final share = size.length / 2 / (math.tan(math.pi / 6) * _postReach);
  return ProvidedLod(const ModelLodInfo(screenSizes: []), shadowLevelOffset: 0, cullScreenSize: share);
}

/// A road's or junction's still parts, uploaded once a mesh and device.
typedef _Uploaded = (RoadMeshData, ModelUploader, List<_Piece>);

/// What [mesh] draws that never changes: one mesh of all that lies flat and
/// one of all that casts shadows (its poles), in a white material, the
/// colours in their vertices; and one of each part that glows.
List<_Piece> _piecesOf(Expando<_Uploaded> cache, Object owner, RoadMeshData mesh, RenderProviderContext context) {
  var pieces = cache[owner];
  if (pieces == null || !identical(pieces.$1, mesh) || !identical(pieces.$2, context.uploader)) {
    final plain = <bool, List<RoadMeshPart>>{};
    final out = <_Piece>[];
    for (final part in mesh.parts) {
      if (part.triangleCount == 0) continue;
      if (part.emissive > 0) {
        // Its glow is its material's, so it can't share one.
        out.add((
          primitive: context.uploader.uploadPrimitive(
            Shape3DMesh(positions: part.positions, normals: part.normals, uvs: part.uvs, indices: part.indices).toPrimitive(),
          ),
          color: part.color,
          emissive: part.emissive,
          shadows: part.shadows,
          lod: null,
        ));
      } else {
        (plain[part.shadows] ??= []).add(part);
      }
    }
    for (final MapEntry(key: shadows, value: parts) in plain.entries) {
      final primitive = context.uploader.uploadPrimitive(_merged(parts));
      out.add((
        primitive: primitive,
        color: const Color(0xFFFFFFFF),
        emissive: 0,
        shadows: shadows,
        lod: shadows ? _posts(primitive) : null,
      ));
    }
    pieces = cache[owner] = (mesh, context.uploader, out);
  }
  return pieces.$3;
}

/// Draws a [Road3DComponent]: the asphalt, sidewalks, kerbs and markings the
/// traffic system made for it, and its street lamps, lit while the level's
/// lights are on.
final class RoadRenderProvider extends RenderProvider<Road3DComponent> {
  RoadRenderProvider();

  final _Lamp _lamp = _Lamp();
  final Expando<_Uploaded> _uploaded = Expando();

  @override
  Object? revisionOf(Road3DComponent road) => (road.mesh, road.lit);

  @override
  void build(RenderProviderContext context, Entity entity, Road3DComponent road, RenderProviderOutput out) {
    final mesh = road.mesh;
    if (mesh == null) return;
    // The road once, not again each time its lamps go on or off.
    for (final p in _piecesOf(_uploaded, road, mesh, context)) {
      out.addMesh(p.primitive, _Materials.of(context, p.color, emissive: p.emissive), castShadows: p.shadows, lod: p.lod);
    }
    if (mesh.lamps.isEmpty) return;
    final color = road.lit ? RoadMeshes.streetLit : RoadMeshes.streetDark;
    out.addBatch(
      _lamp.of(context),
      _Materials.of(context, color, emissive: road.lit ? 5 : 0),
      [for (final slot in mesh.lamps) slot.local],
      castShadows: false,
      maxDistance: 500,
    );
  }
}

/// What a walk light shows.
enum _Walk { stop, walk, dark }

/// Draws a [Junction3DComponent]: its asphalt and corners, its traffic and
/// walk lights (their lamps as the lights show now) and signs.
final class JunctionRenderProvider extends RenderProvider<Junction3DComponent> {
  JunctionRenderProvider();

  final _Lamp _lamp = _Lamp();
  final Expando<_Uploaded> _uploaded = Expando();

  @override
  Object? revisionOf(Junction3DComponent junction) => (junction.mesh, _lights(junction));

  /// What the lights show, one number: each approach's lamps and its walk
  /// light.
  static int _lights(Junction3DComponent junction) {
    final live = junction.live;
    final signals = live?.signals;
    if (live == null || signals == null) return 0;
    var key = 1;
    for (final a in live.approaches) {
      key = (key * 3 + signals.stateOf(a.index).index) * 3 + _walk(signals, a.index).index;
    }
    return key;
  }

  /// What a walk light over approach [approach]'s road shows: walk while
  /// it has red long enough to cross, don't walk flashing as its green
  /// nears, don't walk.
  static _Walk _walk(TrafficSignals signals, int approach) {
    if (signals.stateOf(approach) != SignalState.red) return _Walk.stop;
    if (signals.untilGreen(approach) > 5) return _Walk.walk;
    return (signals.time * 2).floor().isEven ? _Walk.stop : _Walk.dark;
  }

  @override
  void build(RenderProviderContext context, Entity entity, Junction3DComponent junction, RenderProviderOutput out) {
    final mesh = junction.mesh;
    if (mesh == null) return;
    // The still parts once, not again each time a light changes.
    for (final p in _piecesOf(_uploaded, junction, mesh, context)) {
      out.addMesh(p.primitive, _Materials.of(context, p.color, emissive: p.emissive), castShadows: p.shadows, lod: p.lod);
    }
    if (mesh.lamps.isEmpty) return;
    final quad = _lamp.of(context);
    final signals = junction.live?.signals;
    final groups = <(LampKind, int, bool), List<Matrix4>>{};
    for (final slot in mesh.lamps) {
      final bool lit;
      switch (slot.kind) {
        case LampKind.signal:
          final state = signals?.stateOf(slot.approach) ?? SignalState.red;
          lit = switch (state) {
            SignalState.red => slot.lamp == 0,
            SignalState.amber => slot.lamp == 1,
            SignalState.green => slot.lamp == 2,
          };
        case LampKind.walk:
          final walk = signals == null ? _Walk.stop : _walk(signals, slot.approach);
          lit = slot.lamp == 1 ? walk == _Walk.walk : walk == _Walk.stop;
        case LampKind.street:
          continue;
      }
      (groups[(slot.kind, slot.lamp, lit)] ??= []).add(slot.local);
    }
    for (final MapEntry(key: (kind, index, lit), value: locals) in groups.entries) {
      final color = kind == LampKind.walk
          ? (lit ? RoadMeshes.walkLit[index] : RoadMeshes.walkDark[index])
          : (lit ? RoadMeshes.lampLit[index] : RoadMeshes.lampDark[index]);
      out.addBatch(quad, _Materials.of(context, color, emissive: lit ? 6 : 0), locals, castShadows: false, maxDistance: 400);
    }
  }
}

/// Draws every traffic car's lights, from the level's
/// [TrafficSettings3DComponent]: head and tail lights while the level's
/// lights are on, brake lights while a car brakes. One batch of each for
/// all the cars (a draw a light a car would cost far more), built again
/// each step while any shows.
final class CarLightsRenderProvider extends RenderProvider<TrafficSettings3DComponent> {
  CarLightsRenderProvider();

  final _Lamp _lamp = _Lamp();

  static const Color _head = Color(0xFFFFF4D6), _tail = Color(0xFFFF1E10);

  @override
  Object? revisionOf(TrafficSettings3DComponent settings) => settings.lightsRevision;

  @override
  void build(RenderProviderContext context, Entity entity, TrafficSettings3DComponent settings, RenderProviderOutput out) {
    final world = entity.world;
    final system = world?.getSystem<TrafficSystem>();
    if (system == null) return;
    final heads = <Matrix4>[], tails = <Matrix4>[], brakes = <Matrix4>[];
    // Into the settings entity's space.
    final toLocal = Matrix4.identity();
    entity.getComponent<TransformComponent>()?.localToWorldInto(toLocal);
    toLocal.invert();
    final carWorld = Matrix4.identity();
    void lights(Entity e, {required bool on, required bool braking, required Vector3 size, required Vector3 at}) {
      if (!on && !braking) return;
      final t = e.getComponent<TransformComponent>();
      if (t == null) return;
      t.localToWorldInto(carWorld);
      final m = toLocal * carWorld;
      // Its own lamps, or at the ends of its box. Its front is -Z; +Y is
      // down.
      final own = e.getComponent<CarLights3DComponent>();
      final x = size.x / 2 - 0.24;
      final head = own?.headlight ?? Vector3(x, at.y + size.y * 0.15, at.z - size.z / 2 - 0.03);
      final tail = own?.taillight ?? Vector3(x, at.y - size.y * 0.02, at.z + size.z / 2 + 0.03);
      final headSize = own?.headlightSize ?? Vector2(0.26, 0.13), tailSize = own?.taillightSize ?? Vector2(0.24, 0.12);
      for (final s in [-1.0, 1.0]) {
        if (on) heads.add(m * _lampAt(head.x * s, head.y, head.z, forward: true, w: headSize.x, h: headSize.y));
        (braking ? brakes : tails).add(m * _lampAt(tail.x * s, tail.y, tail.z, forward: false, w: tailSize.x, h: tailSize.y));
      }
    }

    for (final e in system.cars) {
      final car = e.getComponent<TrafficCar3DComponent>()!;
      lights(e, on: car.lightsOn, braking: car.braking, size: car.lightBox, at: car.lightBoxAt);
    }
    // The player's car (a wheeled vehicle traffic keeps clear of): lit with
    // the street, its brake lights as it brakes.
    for (final e in world!.query(const [TrafficObstacle3DComponent, WheeledVehicle3DComponent, TransformComponent])) {
      if (e.hasComponent<TrafficCar3DComponent>()) continue;
      final collider = e.getComponent<Collider3DComponent>();
      lights(
        e,
        on: settings.lightsOn,
        braking: e.getComponent<WheeledVehicle3DComponent>()!.brake > 0.1,
        size: collider?.size ?? Vector3(1.8, 1.2, 4.4),
        at: collider?.offset ?? Vector3(0, -0.8, 0),
      );
    }
    final quad = _lamp.of(context);
    for (final (list, color, glow) in [(heads, _head, 4.0), (tails, _tail, 1.6), (brakes, _tail, 7.0)]) {
      if (list.isEmpty) continue;
      out.addBatch(quad, _Materials.of(context, color, emissive: glow), list, castShadows: false, maxDistance: 300);
    }
  }

  static Matrix4 _lampAt(double px, double py, double pz, {required bool forward, required double w, required double h}) {
    final m = Matrix4.identity()..setTranslationRaw(px, py, pz);
    // Facing -Z: turned half round the up axis.
    if (forward) m.rotateY(3.141592653589793);
    return m..scaleByDouble(w, h, 1, 1);
  }
}
