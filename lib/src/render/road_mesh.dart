import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:just_game_engine/just_game_engine.dart';

import '../network/traffic_network.dart';
import '../roads/traffic_components.dart';

/// Numbers added one after another: a list of doubles boxes each.
final class _Numbers {
  Float64List _data = Float64List(96);
  int length = 0;

  double operator [](int i) => _data[i];
  void operator []=(int i, double v) => _data[i] = v;

  void _room(int more) {
    if (length + more > _data.length) _data = Float64List(_data.length * 2)..setRange(0, length, _data);
  }

  void add2(double a, double b) {
    _room(2);
    _data[length++] = a;
    _data[length++] = b;
  }

  void add3(double a, double b, double c) {
    _room(3);
    _data[length++] = a;
    _data[length++] = b;
    _data[length++] = c;
  }

  Float32List floats() => Float32List(length)..setRange(0, length, _data);
}

/// Points' numbers added one after another.
final class _Indices {
  Uint32List _data = Uint32List(96);
  int length = 0;

  int operator [](int i) => _data[i];

  void add3(int a, int b, int c) {
    if (length + 3 > _data.length) _data = Uint32List(_data.length * 2)..setRange(0, length, _data);
    _data[length++] = a;
    _data[length++] = b;
    _data[length++] = c;
  }

  Uint32List taken() => _data.sublist(0, length);
}

/// One colour's triangles of a road or junction, in its entity's space.
final class RoadMeshPart {
  RoadMeshPart(this.color, {this.shadows = false, this.emissive = 0});

  /// Its colour.
  final Color color;

  /// Whether it casts shadows (poles do; the road's flat parts need not).
  final bool shadows;

  /// How brightly it glows (a lit lamp), 0 for not.
  final double emissive;

  final _Numbers _p = _Numbers(), _n = _Numbers(), _uv = _Numbers();
  final _Indices _i = _Indices();

  /// How many points it has.
  int get vertexCount => _p.length ~/ 3;

  /// How many triangles it has.
  int get triangleCount => _i.length ~/ 3;

  int _vertex(Vector3 p, Vector3 n, double u, double v) {
    _p.add3(p.x, p.y, p.z);
    _n.add3(n.x, n.y, n.z);
    _uv.add2(u, v);
    return vertexCount - 1;
  }

  /// A triangle wound so the renderer sees its front from the side its
  /// normal faces: the winding whose right-handed normal points the same
  /// way, as the engine's `MeshBuilder` winds its shapes. (Wound the other
  /// way, the double-sided road draws its back face from above: lit from
  /// below, it gets no sun and so shows no shadows.)
  void _tri(int a, int b, int c) {
    final p = _p, n = _n;
    final ax = p[a * 3], ay = p[a * 3 + 1], az = p[a * 3 + 2];
    final ux = p[b * 3] - ax, uy = p[b * 3 + 1] - ay, uz = p[b * 3 + 2] - az;
    final vx = p[c * 3] - ax, vy = p[c * 3 + 1] - ay, vz = p[c * 3 + 2] - az;
    final gx = uy * vz - uz * vy, gy = uz * vx - ux * vz, gz = ux * vy - uy * vx;
    final facing = gx * n[a * 3] + gy * n[a * 3 + 1] + gz * n[a * 3 + 2];
    if (facing < 0) {
      _i.add3(a, c, b);
    } else {
      _i.add3(a, b, c);
    }
  }

  void _quad(Vector3 a, Vector3 b, Vector3 c, Vector3 d, Vector3 n) {
    final ia = _vertex(a, n, 0, 0), ib = _vertex(b, n, 1, 0), ic = _vertex(c, n, 1, 1), id = _vertex(d, n, 0, 1);
    _tri(ia, ib, ic);
    _tri(ia, ic, id);
  }

  /// Its points, x y z each.
  Float32List get positions => _p.floats();

  /// Its normals.
  Float32List get normals => _n.floats();

  /// Its texture coordinates.
  Float32List get uvs => _uv.floats();

  /// Its triangles.
  Uint32List get indices => _i.taken();

  void _transform(Matrix4 m) {
    final v = Vector3.zero(), o = Vector3.zero();
    for (var k = 0; k < _p.length; k += 3) {
      v.setValues(_p[k], _p[k + 1], _p[k + 2]);
      m.transformPointInto(v, o);
      _p
        ..[k] = o.x
        ..[k + 1] = o.y
        ..[k + 2] = o.z;
      v.setValues(_n[k], _n[k + 1], _n[k + 2]);
      m.transformDirectionInto(v, o);
      o.normalize();
      _n
        ..[k] = o.x
        ..[k + 1] = o.y
        ..[k + 2] = o.z;
    }
  }
}

/// Where a junction's signal lamps are, which approach each shows and
/// which of red, amber and green it is.
/// What a lamp shows.
enum LampKind {
  /// A traffic light's: red, amber or green for its approach.
  signal,

  /// A pedestrian light's at a zebra: don't walk or walk over its approach.
  walk,

  /// A street lamp's head: lit while the level's lights are on.
  street,
}

/// A lamp a road or junction draws lit or dark as what it shows changes.
final class LampSlot {
  /// A lamp at [local] showing [approach]'s [lamp].
  const LampSlot(this.local, this.approach, this.lamp, {this.kind = LampKind.signal});

  /// The lamp's place and turn in the entity's space (a unit square facing
  /// +Z, scaled to the lamp).
  final Matrix4 local;

  /// The approach index it shows (a signal's or a walk light's).
  final int approach;

  /// A signal's: 0 red, 1 amber, 2 green. A walk light's: 0 don't walk,
  /// 1 walk.
  final int lamp;

  /// What it shows.
  final LampKind kind;
}

/// A road's or junction's meshes, made from its network, in its entity's
/// space: what draws it and what it collides as.
final class RoadMeshData {
  RoadMeshData._();

  /// Its parts, one a colour.
  final List<RoadMeshPart> parts = [];

  /// Its lamps: a junction's traffic and walk lights, a road's street
  /// lamps.
  final List<LampSlot> lamps = [];

  /// What it collides as: its asphalt, kerbs and sidewalks.
  late final SolidMesh solid;

  /// How many triangles it has, all parts.
  int get triangleCount => parts.fold(0, (a, p) => a + p.triangleCount);

  final Map<int, RoadMeshPart> _byColor = {};

  RoadMeshPart _part(Color color, {bool shadows = false, double emissive = 0}) =>
      _byColor.putIfAbsent(color.toARGB32() ^ (shadows ? 1 << 30 : 0), () {
        final p = RoadMeshPart(color, shadows: shadows, emissive: emissive);
        parts.add(p);
        return p;
      });

  void _finish(Matrix4 worldToLocal, Set<RoadMeshPart> solidParts) {
    for (final p in parts) {
      p._transform(worldToLocal);
    }
    var points = 0, corners = 0;
    for (final p in solidParts) {
      points += p._p.length;
      corners += p._i.length;
    }
    final pos = Float32List(points), idx = Uint32List(corners);
    var at = 0, to = 0;
    for (final p in solidParts) {
      final base = at ~/ 3;
      for (var k = 0; k < p._p.length; k++) {
        pos[at++] = p._p[k];
      }
      // Wound as drawn: physics reads a triangle's front as the renderer
      // does, and a wheel's ground test ignores back faces (a road wound
      // the other way lets wheels fall through it).
      for (var k = 0; k < p._i.length; k++) {
        idx[to++] = base + p._i[k];
      }
    }
    solid = SolidMesh(pos, idx);
  }
}

/// Builds road and junction meshes from a [TrafficNetwork].
abstract final class RoadMeshes {
  static const Color _white = Color(0xFFEDEDE6);
  static const Color _yellow = Color(0xFFE9B83A);
  static const Color _kerb = Color(0xFF8E8A82);
  static const Color _pole = Color(0xFF3A3F45);
  static const Color _head = Color(0xFF1E2125);
  static const Color _stopRed = Color(0xFFC62828);

  /// The lamps' colours, lit and dark: red, amber, green.
  static const List<Color> lampLit = [Color(0xFFFF2A1A), Color(0xFFFFB300), Color(0xFF22E05A)];

  /// See [lampLit].
  static const List<Color> lampDark = [Color(0xFF3A1210), Color(0xFF3A2C0C), Color(0xFF0F3018)];

  /// A walk light's lamps, lit and dark: don't walk, walk.
  static const List<Color> walkLit = [Color(0xFFFF7A1A), Color(0xFFF2F6FF)];

  /// See [walkLit].
  static const List<Color> walkDark = [Color(0xFF3A2414), Color(0xFF2A2D33)];

  /// A street lamp's head, lit and by day.
  static const Color streetLit = Color(0xFFFFE2A0), streetDark = Color(0xFFCFD3D6);

  static final Vector3 _up = Vector3(0, -1, 0);

  /// [road]'s mesh, in the space [worldToLocal] takes the world to.
  static RoadMeshData road(TrafficNetwork net, TrafficRoad road, Matrix4 worldToLocal) {
    final out = RoadMeshData._();
    final c = road.comp;
    final solid = <RoadMeshPart>{};
    if (road.end - road.start >= 1) {
      final sg = net.side == DrivingSide.right ? 1.0 : -1.0;
      final fEdge = sg * (c.median / 2 + c.laneWidth * c.lanesForward);
      final bEdge = -sg * (c.median / 2 + c.laneWidth * c.lanesBackward);
      final lo = math.min(fEdge, bEdge), hi = math.max(fEdge, bEdge);
      final ds = <double>[road.start];
      for (var i = 0; i < road.pointCount; i++) {
        final d = road.alongAt(i);
        if (d > road.start + 0.05 && d < road.end - 0.05) ds.add(d);
      }
      ds.add(road.end);
      final asphalt = out._part(c.asphaltColor);
      solid.add(asphalt);
      final pos = Vector3.zero(), right = Vector3.zero();
      final frames = <(Vector3, Vector3, Vector3)>[]; // point, right, up
      for (final d in ds) {
        road.frameAt(d, pos, right);
        final t = Vector3.zero(), q = Vector3.zero();
        road.frameAt(math.min(d + 0.5, road.length), t, q);
        road.frameAt(math.max(d - 0.5, 0), q, Vector3.zero());
        final tangent = (t - q)..normalize();
        final up = right.cross(tangent)..normalize();
        if (up.y > 0) up.scale(-1);
        frames.add((Vector3.copy(pos), Vector3.copy(right), up));
      }
      Vector3 at(int i, double lateral, [double lift = 0]) {
        final (p, r, u) = frames[i];
        return p + r * lateral + u * lift;
      }

      // Asphalt.
      _strip(asphalt, frames.length, (i) => at(i, lo), (i) => at(i, hi), (i) => frames[i].$3, ds);
      // Sidewalks, kerbs.
      if (c.sidewalkWidth > 0) {
        final walk = out._part(c.sidewalkColor);
        final kerb = out._part(_kerb);
        solid
          ..add(walk)
          ..add(kerb);
        final k = c.kerbHeight;
        _strip(walk, frames.length, (i) => at(i, hi, k), (i) => at(i, hi + c.sidewalkWidth, k), (i) => frames[i].$3, ds);
        _strip(walk, frames.length, (i) => at(i, lo - c.sidewalkWidth, k), (i) => at(i, lo, k), (i) => frames[i].$3, ds);
        // Kerb faces towards the road, and the sidewalks' outer edges.
        _wall(kerb, frames.length, (i) => at(i, hi), (i) => at(i, hi, k), (i) => -frames[i].$2);
        _wall(kerb, frames.length, (i) => at(i, lo, k), (i) => at(i, lo), (i) => frames[i].$2);
        _wall(kerb, frames.length, (i) => at(i, hi + c.sidewalkWidth, k), (i) => at(i, hi + c.sidewalkWidth), (i) => frames[i].$2);
        _wall(kerb, frames.length, (i) => at(i, lo - c.sidewalkWidth), (i) => at(i, lo - c.sidewalkWidth, k), (i) => -frames[i].$2);
      }
      if (c.markings) {
        final white = out._part(_white), yellow = out._part(_yellow);
        const lift = 0.012, line = 0.12;
        void stripe(RoadMeshPart part, double lateral, double from, double to) {
          // A line [line] wide centred on [lateral], from..to along the road.
          final i0 = _index(ds, from), i1 = _index(ds, to);
          if (i1 <= i0) return;
          for (var i = i0; i < i1; i++) {
            part._quad(at(i, lateral - line / 2, lift), at(i, lateral + line / 2, lift), at(i + 1, lateral + line / 2, lift), at(i + 1, lateral - line / 2, lift), frames[i].$3);
          }
        }

        void dashed(RoadMeshPart part, double lateral) {
          for (var d = road.start + 2; d + 3 < road.end - 2; d += 9) {
            _dash(part, road, lateral, d, d + 3, line, lift);
          }
        }

        final two = c.lanesForward > 0 && c.lanesBackward > 0;
        if (two) {
          if (c.median > 0) {
            stripe(yellow, sg * (c.median / 2 + 0.2), road.start, road.end);
            stripe(yellow, -sg * (c.median / 2 + 0.2), road.start, road.end);
          } else {
            stripe(yellow, 0.1, road.start, road.end);
            stripe(yellow, -0.1, road.start, road.end);
          }
        }
        for (var k = 1; k < c.lanesForward; k++) {
          dashed(white, sg * (c.median / 2 + c.laneWidth * k));
        }
        for (var k = 1; k < c.lanesBackward; k++) {
          dashed(white, -sg * (c.median / 2 + c.laneWidth * k));
        }
        stripe(white, lo + 0.3, road.start, road.end);
        stripe(white, hi - 0.3, road.start, road.end);
        // Stop lines and crossings at its junctions.
        for (final atEnd in [false, true]) {
          final j = atEnd ? road.endJunction : road.startJunction;
          if (j == null || j.deadEnd || j.comp == null) continue;
          final a = j.approaches.firstWhere((x) => identical(x.road, road) && x.atRoadEnd == atEnd, orElse: () => j.approaches.first);
          if (!identical(a.road, road)) continue;
          double along(double fromBox) => atEnd ? road.end - fromBox : road.start + fromBox;
          if (a.hasCrosswalk) {
            final cw = a.crosswalkTo - a.crosswalkFrom;
            final d0 = math.min(along(0.3), along(cw - 0.3)), d1 = math.max(along(0.3), along(cw - 0.3));
            for (var lat = lo + 0.5; lat + 0.5 <= hi - 0.3; lat += 1.0) {
              _dash(white, road, lat + 0.25, d0, d1, 0.5, lift);
            }
          }
          if (j.control != JunctionControl.uncontrolled && a.incoming.isNotEmpty) {
            final d = along(a.stopLine - a.box);
            // Across the lanes coming in: forward ones at its end.
            final inner = (atEnd ? sg : -sg) * c.median / 2;
            final outer = atEnd ? fEdge : bEdge;
            final from = math.min(inner, outer), to = math.max(inner, outer);
            final dash = j.control == JunctionControl.giveWay && a.minor;
            if (dash) {
              for (var lat = from + 0.2; lat + 0.5 <= to - 0.1; lat += 1.0) {
                _bar(white, road, lat, lat + 0.5, d, 0.3, lift);
              }
            } else {
              _bar(white, road, from + 0.1, to - 0.1, d, 0.4, lift);
            }
          }
        }
      }
    }
    if (road.end - road.start >= 1 && c.streetLights > 0 && c.sidewalkWidth > 0) _streetLights(net, road, out, worldToLocal);
    out._finish(worldToLocal, solid);
    return out;
  }

  /// Street lamps along both of [road]'s sidewalks, by the kerb, every
  /// [Road3DComponent.streetLights] metres, the two sides staggered: a pole,
  /// an arm out over the road, a head lit downwards.
  static void _streetLights(TrafficNetwork net, TrafficRoad road, RoadMeshData out, Matrix4 worldToLocal) {
    final c = road.comp;
    final sg = net.side == DrivingSide.right ? 1.0 : -1.0;
    final fEdge = sg * (c.median / 2 + c.laneWidth * c.lanesForward);
    final bEdge = -sg * (c.median / 2 + c.laneWidth * c.lanesBackward);
    final lo = math.min(fEdge, bEdge), hi = math.max(fEdge, bEdge);
    final pole = out._part(_pole, shadows: true);
    final head = out._part(_head, shadows: true);
    const height = 7.0, arm = 1.8;
    final p = Vector3.zero(), r = Vector3.zero(), q = Vector3.zero();
    final spacing = math.max(8.0, c.streetLights);
    for (final (edge, out_, stagger) in [(hi, 1.0, 0.0), (lo, -1.0, 0.5)]) {
      for (var d = road.start + 4 + spacing * stagger; d <= road.end - 4; d += spacing) {
        road.frameAt(d, p, r);
        road.frameAt(math.min(d + 0.5, road.length), q, Vector3.zero());
        final along = (q - p)..y = 0;
        if (along.length2Safe < 1e-9) continue;
        along.normalize();
        final side = r * out_; // away from the road
        final base = p + side * (edge * out_ + 0.45) + _up * c.kerbHeight;
        _box(pole, base + _up * (height / 2), along, 0.08, height / 2, 0.08);
        final armMid = base + _up * (height - 0.1) - side * (arm / 2);
        _box(pole, armMid, side, arm / 2 + 0.05, 0.05, 0.05);
        final lamp = base + _up * (height - 0.2) - side * arm;
        _box(head, lamp, side, 0.32, 0.07, 0.16);
        out.lamps.add(LampSlot(_facingDown(lamp - _up * 0.075, along, 0.56, 0.26, worldToLocal), -1, 0, kind: LampKind.street));
      }
    }
  }

  /// A unit square under [centre] lit downwards: [width] along [along],
  /// [depth] across it, in the space [worldToLocal] takes the world to.
  static Matrix4 _facingDown(Vector3 centre, Vector3 along, double width, double depth, Matrix4 worldToLocal) {
    final x = Vector3(along.x, 0, along.z)..normalize();
    final y = Vector3(x.z, 0, -x.x);
    final m = Matrix4.zero();
    final s = m.storage;
    s
      ..[0] = x.x * width
      ..[1] = x.y * width
      ..[2] = x.z * width
      ..[4] = y.x * depth
      ..[5] = y.y * depth
      ..[6] = y.z * depth
      // +Y is down: its front faces it.
      ..[9] = 1
      ..[12] = centre.x
      ..[13] = centre.y
      ..[14] = centre.z
      ..[15] = 1;
    return worldToLocal * m;
  }

  static int _index(List<double> ds, double d) {
    var best = 0;
    for (var i = 0; i < ds.length; i++) {
      if ((ds[i] - d).abs() < (ds[best] - d).abs()) best = i;
    }
    return best;
  }

  /// A strip between two edges along points 0..n-1.
  static void _strip(RoadMeshPart part, int n, Vector3 Function(int) left, Vector3 Function(int) right, Vector3 Function(int) normal, List<double> ds) {
    final base = part.vertexCount;
    for (var i = 0; i < n; i++) {
      final nn = normal(i);
      part
        .._vertex(left(i), nn, 0, ds[i])
        .._vertex(right(i), nn, 1, ds[i]);
    }
    for (var i = 0; i < n - 1; i++) {
      final a = base + i * 2;
      part
        .._tri(a, a + 1, a + 3)
        .._tri(a, a + 3, a + 2);
    }
  }

  /// A wall along points 0..n-1 between a low and a high edge.
  static void _wall(RoadMeshPart part, int n, Vector3 Function(int) low, Vector3 Function(int) high, Vector3 Function(int) normal) {
    final base = part.vertexCount;
    for (var i = 0; i < n; i++) {
      final nn = normal(i);
      part
        .._vertex(low(i), nn, i.toDouble(), 0)
        .._vertex(high(i), nn, i.toDouble(), 1);
    }
    for (var i = 0; i < n - 1; i++) {
      final a = base + i * 2;
      part
        .._tri(a, a + 1, a + 3)
        .._tri(a, a + 3, a + 2);
    }
  }

  /// A painted dash [width] wide centred on [lateral], from..to along.
  static void _dash(RoadMeshPart part, TrafficRoad road, double lateral, double from, double to, double width, double lift) {
    final p = Vector3.zero(), r = Vector3.zero(), q = Vector3.zero(), s = Vector3.zero();
    final steps = math.max(1, ((to - from) / 3).ceil());
    for (var k = 0; k < steps; k++) {
      final a = from + (to - from) * k / steps, b = from + (to - from) * (k + 1) / steps;
      road.frameAt(a, p, r);
      road.frameAt(b, q, s);
      final up = Vector3.copy(_up)..scale(lift);
      part._quad(p + r * (lateral - width / 2) + up, p + r * (lateral + width / 2) + up, q + s * (lateral + width / 2) + up, q + s * (lateral - width / 2) + up, _up);
    }
  }

  /// A painted bar across the road from [from] to [to] (lateral), [depth]
  /// along it, centred on [at].
  static void _bar(RoadMeshPart part, TrafficRoad road, double from, double to, double at, double depth, double lift) {
    final p = Vector3.zero(), r = Vector3.zero(), q = Vector3.zero(), s = Vector3.zero();
    road.frameAt(at - depth / 2, p, r);
    road.frameAt(at + depth / 2, q, s);
    final up = Vector3.copy(_up)..scale(lift);
    part._quad(p + r * from + up, p + r * to + up, q + s * to + up, q + s * from + up, _up);
  }

  /// [j]'s mesh — its asphalt with rounded kerbs, its corners' sidewalks,
  /// and its lights or signs — in the space [worldToLocal] takes the world
  /// to.
  static RoadMeshData junction(TrafficNetwork net, TrafficJunction j, Matrix4 worldToLocal) {
    final out = RoadMeshData._();
    final solid = <RoadMeshPart>{};
    if (j.deadEnd || j.comp == null || j.approaches.isEmpty) {
      out._finish(worldToLocal, solid);
      return out;
    }
    final comp = j.comp!;
    final c = j.centre;
    // Each approach's asphalt and sidewalk edges at the box, ordered by
    // angle round the junction.
    final ends = <_End>[];
    for (final a in j.approaches) {
      final road = a.road;
      final rc = road.comp;
      final sg = net.side == DrivingSide.right ? 1.0 : -1.0;
      final fEdge = sg * (rc.median / 2 + rc.laneWidth * rc.lanesForward);
      final bEdge = -sg * (rc.median / 2 + rc.laneWidth * rc.lanesBackward);
      final lo = math.min(fEdge, bEdge), hi = math.max(fEdge, bEdge);
      final p = Vector3.zero(), r = Vector3.zero();
      road.frameAt(a.atRoadEnd ? road.end : road.start, p, r);
      final e1 = p + r * lo, e2 = p + r * hi;
      final s1 = p + r * (lo - rc.sidewalkWidth), s2 = p + r * (hi + rc.sidewalkWidth);
      // First (clockwise-most) and second edges by angle round the centre.
      double ang(Vector3 v) => math.atan2(v.x - c.x, v.z - c.z);
      final base = math.atan2(a.direction.x, a.direction.z);
      double rel(Vector3 v) {
        var d = ang(v) - base;
        while (d > math.pi) {
          d -= 2 * math.pi;
        }
        while (d < -math.pi) {
          d += 2 * math.pi;
        }
        return d;
      }

      final firstIsLo = rel(e1) < rel(e2);
      ends.add(_End(
        a,
        firstIsLo ? e1 : e2,
        firstIsLo ? e2 : e1,
        firstIsLo ? s1 : s2,
        firstIsLo ? s2 : s1,
        rc.sidewalkWidth,
        rc.kerbHeight,
        rc.sidewalkColor,
        rc.asphaltColor,
      ));
    }
    ends.sort((x, y) => math.atan2(x.approach.direction.x, x.approach.direction.z).compareTo(math.atan2(y.approach.direction.x, y.approach.direction.z)));
    final asphalt = out._part(ends.first.asphalt);
    solid.add(asphalt);
    // The ring round the asphalt: each end's two edges, and between ends a
    // kerb rounded by the corner radius.
    final ring = <Vector3>[];
    final corners = <_Corner>[];
    final straightSides = <(_End, _End, Vector3?)>[]; // a, b, and a bend's outer kerb corner
    for (var i = 0; i < ends.length; i++) {
      final a = ends[i], b = ends[(i + 1) % ends.length];
      ring
        ..add(a.first)
        ..add(a.second);
      if (ends.length < 2) continue;
      var gap = math.atan2(b.approach.direction.x, b.approach.direction.z) - math.atan2(a.approach.direction.x, a.approach.direction.z);
      while (gap <= 0) {
        gap += 2 * math.pi;
      }
      if (gap > math.pi - 0.05) {
        // A straight side (a T's), or a bend's outside: the kerbs run on
        // to where they meet.
        final da = Vector3(a.approach.direction.x, 0, a.approach.direction.z);
        final db = Vector3(b.approach.direction.x, 0, b.approach.direction.z);
        final k = gap > math.pi + 0.05 ? _meet(a.second, da, b.first, db) : null;
        if (k != null) {
          k.y = (a.second.y + b.first.y) / 2;
          ring.add(k);
        }
        straightSides.add((a, b, k));
        continue;
      }
      final corner = _corner(a, b, comp.cornerRadius);
      corners.add(corner);
      ring.addAll(corner.arc);
    }
    // A fan from the middle.
    final mid = asphalt._vertex(c, _up, 0, 0);
    final ids = [for (final p in ring) asphalt._vertex(p, _up, p.x - c.x, p.z - c.z)];
    for (var i = 0; i < ids.length; i++) {
      asphalt._tri(mid, ids[i], ids[(i + 1) % ids.length]);
    }
    // The corners' sidewalks and kerbs.
    for (final k in corners) {
      if (k.walk <= 0 || k.outer == null) continue;
      final walk = out._part(k.color);
      final kerb = out._part(_kerb);
      solid
        ..add(walk)
        ..add(kerb);
      final lift = _up * k.kerb;
      // Inner edge: the kerb line from a's edge to b's (the arc), outer:
      // a's sidewalk edge, the outer corner, b's sidewalk edge.
      final poly = <Vector3>[k.aOuter, ...k.arcFull, k.bOuter];
      final q = k.outer! + lift;
      final iq = walk._vertex(q, _up, 0, 0);
      final ip = [for (final p in poly) walk._vertex(p + lift, _up, p.x, p.z)];
      for (var i = 0; i < ip.length - 1; i++) {
        walk._tri(iq, ip[i], ip[i + 1]);
      }
      // Kerb faces along the arc, facing the road.
      for (var i = 0; i < k.arcFull.length - 1; i++) {
        final p0 = k.arcFull[i], p1 = k.arcFull[i + 1];
        final n = ((p0 + p1) * 0.5 - k.centre)..y = 0;
        if (n.length2Safe > 0) n.normalize();
        kerb._quad(p0, p1, p1 + lift, p0 + lift, n);
      }
    }
    // Sidewalk along straight sides and round bends' outsides.
    for (final (a, b, k) in straightSides) {
      if (a.walk <= 0 || b.walk <= 0) continue;
      final walk = out._part(a.walkColor);
      final kerb = out._part(_kerb);
      solid
        ..add(walk)
        ..add(kerb);
      final lift = _up * math.max(a.kerb, b.kerb);
      final ua = (a.second - a.mid)..y = 0;
      final ub = (b.first - b.mid)..y = 0;
      if (ua.length2Safe > 0) ua.normalize();
      if (ub.length2Safe > 0) ub.normalize();
      final aOuter = a.second + ua * a.walk, bOuter = b.first + ub * b.walk;
      if (k == null) {
        walk._quad(a.second + lift, aOuter + lift, bOuter + lift, b.first + lift, _up);
        final n = (ua + ub)..normalize();
        kerb._quad(a.second, b.first, b.first + lift, a.second + lift, -n);
      } else {
        final da = Vector3(a.approach.direction.x, 0, a.approach.direction.z);
        final db = Vector3(b.approach.direction.x, 0, b.approach.direction.z);
        final q = _meet(aOuter, da, bOuter, db);
        if (q == null) continue;
        q.y = k.y;
        walk
          .._quad(a.second + lift, aOuter + lift, q + lift, k + lift, _up)
          .._quad(k + lift, q + lift, bOuter + lift, b.first + lift, _up);
        kerb
          .._quad(a.second, k, k + lift, a.second + lift, -ua)
          .._quad(k, b.first, b.first + lift, k + lift, -ub);
      }
    }
    // Lights and signs.
    final pole = out._part(_pole, shadows: true);
    final head = out._part(_head, shadows: true);
    for (final e in ends) {
      final a = e.approach;
      if (a.incoming.isEmpty) continue;
      final control = j.control;
      if (control == JunctionControl.uncontrolled) continue;
      if ((control == JunctionControl.stop || control == JunctionControl.giveWay) && !a.minor) continue;
      final road = a.road;
      final rc = road.comp;
      final p = Vector3.zero(), r = Vector3.zero();
      final along = a.atRoadEnd ? road.end - (a.stopLine - a.box) : road.start + (a.stopLine - a.box);
      road.frameAt(along, p, r);
      // The incoming traffic's way and its right (driving side).
      final inward = Vector3(-a.direction.x, 0, -a.direction.z);
      final inRight = Vector3(inward.z, 0, -inward.x); // forward × up, up -Y
      final drivingRight = net.side == DrivingSide.right;
      final kerbSide = drivingRight ? inRight : -inRight;
      final halfIn = rc.median / 2 + rc.laneWidth * (a.atRoadEnd ? rc.lanesForward : rc.lanesBackward);
      final base = p + kerbSide * (halfIn + math.max(0.6, math.min(rc.sidewalkWidth * 0.5, 1.2))) + _up * rc.kerbHeight;
      if (control == JunctionControl.lights) {
        const height = 5.2;
        _box(pole, base + _up * (height / 2), inward, 0.09, height / 2, 0.09);
        // An arm over the lanes, a head at its end, one on the pole.
        final reach = halfIn + 0.6;
        final armMid = base + _up * (height - 0.15) - kerbSide * (reach / 2);
        _box(pole, armMid, kerbSide, reach / 2 + 0.1, 0.06, 0.06);
        final armEnd = base + _up * (height - 0.15) - kerbSide * (reach * 0.8);
        for (final (spot, scale) in [(armEnd + _up * -0.6, 1.0), (base + _up * 2.9 - inward * 0.18, 0.8)]) {
          _box(head, spot, kerbSide, 0.2 * scale, 0.55 * scale, 0.14 * scale);
          for (var lamp = 0; lamp < 3; lamp++) {
            final centre = spot + _up * ((0.34 - lamp * 0.34) * scale) - inward * (0.15 * scale);
            out.lamps.add(LampSlot(_facing(centre, -inward, 0.24 * scale, worldToLocal), a.index, lamp));
          }
        }
      } else {
        // A sign: an octagon for stop, a triangle for giving way.
        _box(pole, base + _up * 1.25, inward, 0.05, 1.25, 0.05);
        final plate = base + _up * 2.35 - inward * 0.07;
        final stop = control == JunctionControl.allWayStop || control == JunctionControl.stop;
        final face = out._part(stop ? _stopRed : _white, shadows: true);
        // An octagon flat-topped; a triangle point down, white in a red rim.
        _disc(face, plate, -inward, stop ? 0.38 : 0.34, stop ? 8 : 3, start: stop ? math.pi / 8 : 0);
        if (!stop) {
          final rim = out._part(_stopRed, shadows: true);
          _disc(rim, plate + inward * 0.01, -inward, 0.55, 3);
        }
      }
    }
    if (j.control == JunctionControl.lights) _walkLights(net, j, out, worldToLocal);
    out._finish(worldToLocal, solid);
    return out;
  }

  /// Pedestrian lights at each zebra under [j]'s lights: a short pole on
  /// the sidewalk at each end, its head facing across the road to the
  /// people waiting there: don't walk over walk.
  static void _walkLights(TrafficNetwork net, TrafficJunction j, RoadMeshData out, Matrix4 worldToLocal) {
    final pole = out._part(_pole, shadows: true);
    final head = out._part(_head, shadows: true);
    final sg = net.side == DrivingSide.right ? 1.0 : -1.0;
    final p = Vector3.zero(), r = Vector3.zero();
    for (final a in j.approaches) {
      if (!a.hasCrosswalk) continue;
      final road = a.road, c = road.comp;
      final fEdge = sg * (c.median / 2 + c.laneWidth * c.lanesForward);
      final bEdge = -sg * (c.median / 2 + c.laneWidth * c.lanesBackward);
      final lo = math.min(fEdge, bEdge), hi = math.max(fEdge, bEdge);
      final cw = a.crosswalkTo - a.crosswalkFrom;
      road.frameAt(a.atRoadEnd ? road.end - cw / 2 : road.start + cw / 2, p, r);
      final ends = [p + r * (lo - 0.55) + _up * c.kerbHeight, p + r * (hi + 0.55) + _up * c.kerbHeight];
      for (var e = 0; e < 2; e++) {
        final base = ends[e], other = ends[1 - e];
        final across = (other - base)..y = 0;
        if (across.length2Safe < 1e-6) continue;
        across.normalize();
        _box(pole, base + _up * 1.3, across, 0.05, 1.3, 0.05);
        final h = base + _up * 2.45 + across * 0.12;
        _box(head, h, across, 0.15, 0.3, 0.09);
        for (var lamp = 0; lamp < 2; lamp++) {
          final centre = h + _up * (0.14 - lamp * 0.28) + across * 0.1;
          out.lamps.add(LampSlot(_facing(centre, across, 0.22, worldToLocal), a.index, lamp, kind: LampKind.walk));
        }
      }
    }
  }

  static _Corner _corner(_End a, _End b, double radius) {
    // Kerb lines: a's second edge along a, b's first edge along b.
    final da = Vector3(a.approach.direction.x, 0, a.approach.direction.z);
    final db = Vector3(b.approach.direction.x, 0, b.approach.direction.z);
    final ua = (a.second - a.mid)..y = 0;
    final ub = (b.first - b.mid)..y = 0;
    if (ua.length2Safe > 0) ua.normalize();
    if (ub.length2Safe > 0) ub.normalize();
    final oa = a.second + ua * radius, ob = b.first + ub * radius;
    final centre = _meet(oa, da, ob, db);
    final y = (a.second.y + b.first.y) / 2;
    if (centre == null) {
      return _Corner([], [a.second, b.first], Vector3.zero(), a.second + ua * a.walk, b.first + ub * b.walk, null, 0, 0, a.walkColor);
    }
    centre.y = y;
    // Tangent points: the centre's feet on the two kerb lines.
    Vector3 foot(Vector3 origin, Vector3 dir) {
      final t = (centre - origin).dot(dir);
      return origin + dir * math.min(t, 0.0);
    }

    final ta = foot(a.second, da)..y = a.second.y;
    final tb = foot(b.first, db)..y = b.first.y;
    final a0 = math.atan2(ta.x - centre.x, ta.z - centre.z);
    final a1 = math.atan2(tb.x - centre.x, tb.z - centre.z);
    var sweep = a1 - a0;
    while (sweep > math.pi) {
      sweep -= 2 * math.pi;
    }
    while (sweep < -math.pi) {
      sweep += 2 * math.pi;
    }
    final r0 = (ta - centre)..y = 0;
    final rad = r0.length;
    final arc = <Vector3>[];
    const steps = 8;
    for (var i = 0; i <= steps; i++) {
      final t = a0 + sweep * i / steps;
      arc.add(Vector3(centre.x + math.sin(t) * rad, y, centre.z + math.cos(t) * rad));
    }
    // The ring's arc runs from ta to tb; the kerb from a's box edge to ta
    // and from tb out to b's box edge is the ring's own edges.
    final full = <Vector3>[a.second, ...arc, b.first];
    // The sidewalks' outer corner: a's and b's outer edges meet.
    final aOuter = a.second + ua * a.walk, bOuter = b.first + ub * b.walk;
    final q = _meet(aOuter, da, bOuter, db);
    if (q != null) q.y = y;
    return _Corner(arc, full, centre, aOuter, bOuter, q, math.min(a.walk, b.walk), math.max(a.kerb, b.kerb), a.walkColor);
  }

  /// Where the level lines p + t·d and q + s·e meet, or null (parallel).
  static Vector3? _meet(Vector3 p, Vector3 d, Vector3 q, Vector3 e) {
    final den = d.x * e.z - d.z * e.x;
    if (den.abs() < 1e-6) return null;
    final t = ((q.x - p.x) * e.z - (q.z - p.z) * e.x) / den;
    return Vector3(p.x + d.x * t, p.y, p.z + d.z * t);
  }

  /// A box of half-sizes [hx] (along [x], level), [hy] (up and down) and
  /// [hz] (level, across [x]) round [centre].
  static void _box(RoadMeshPart part, Vector3 centre, Vector3 x, double hx, double hy, double hz) {
    final ax = Vector3(x.x, 0, x.z)..normalize();
    final az = Vector3(ax.z, 0, -ax.x);
    final ay = Vector3(0, 1, 0);
    void face(Vector3 n, double hn, Vector3 u, double hu, Vector3 v, double hv) {
      final c = centre + n * hn;
      part._quad(c - u * hu - v * hv, c + u * hu - v * hv, c + u * hu + v * hv, c - u * hu + v * hv, n);
    }

    face(ax, hx, az, hz, ay, hy);
    face(-ax, hx, az, hz, ay, hy);
    face(az, hz, ax, hx, ay, hy);
    face(-az, hz, ax, hx, ay, hy);
    face(ay, hy, ax, hx, az, hz);
    face(-ay, hy, ax, hx, az, hz);
  }

  /// A flat regular polygon of [sides] round [centre], facing [normal], its
  /// first corner [start] radians round from straight down.
  static void _disc(RoadMeshPart part, Vector3 centre, Vector3 normal, double radius, int sides, {double start = 0}) {
    final n = Vector3(normal.x, 0, normal.z)..normalize();
    final x = Vector3(n.z, 0, -n.x);
    final down = Vector3(0, 1, 0);
    final mid = part._vertex(centre, n, 0.5, 0.5);
    final ids = <int>[];
    for (var i = 0; i < sides; i++) {
      final t = start + 2 * math.pi * i / sides;
      ids.add(part._vertex(centre + down * (math.cos(t) * radius) + x * (math.sin(t) * radius), n, 0, 0));
    }
    for (var i = 0; i < sides; i++) {
      part._tri(mid, ids[i], ids[(i + 1) % sides]);
    }
  }

  /// A unit square facing +Z turned to face [normal], [size] across at
  /// [centre], then taken into local space.
  static Matrix4 _facing(Vector3 centre, Vector3 normal, double size, Matrix4 worldToLocal) {
    final z = Vector3(normal.x, 0, normal.z)..normalize();
    final x = Vector3(z.z, 0, -z.x);
    final y = Vector3(0, 1, 0);
    final m = Matrix4.zero();
    final s = m.storage;
    s
      ..[0] = x.x * size
      ..[1] = x.y * size
      ..[2] = x.z * size
      ..[4] = y.x * size
      ..[5] = y.y * size
      ..[6] = y.z * size
      ..[8] = z.x
      ..[9] = z.y
      ..[10] = z.z
      ..[12] = centre.x
      ..[13] = centre.y
      ..[14] = centre.z
      ..[15] = 1;
    final out = Matrix4.identity()..setProduct(worldToLocal, m);
    return out;
  }
}

final class _End {
  _End(this.approach, this.first, this.second, this.firstOuter, this.secondOuter, this.walk, this.kerb, this.walkColor, this.asphalt)
    : mid = (first + second) * 0.5;

  final TrafficApproach approach;
  final Vector3 first, second, firstOuter, secondOuter, mid;
  final double walk, kerb;
  final Color walkColor, asphalt;
}

final class _Corner {
  _Corner(this.arc, this.arcFull, this.centre, this.aOuter, this.bOuter, this.outer, this.walk, this.kerb, this.color);

  /// The rounded kerb between the tangent points, and with the box edges at
  /// each end.
  final List<Vector3> arc, arcFull;
  final Vector3 centre, aOuter, bOuter;
  final Vector3? outer;
  final double walk, kerb;
  final Color color;
}

extension on Vector3 {
  double get length2Safe => x * x + y * y + z * z;
}
