import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:just_editor_core/just_editor_core.dart';
import 'package:just_game_engine/just_game_engine.dart';

import '../drive/traffic_system.dart';
import '../network/traffic_network.dart';
import '../network/traffic_path.dart';
import '../network/traffic_signals.dart';
import '../network/walkways.dart';
import '../roads/traffic_components.dart';

/// A scene's traffic network, as its traffic system last built it (in the
/// editor too, where it builds with the game paused); null without one.
TrafficNetwork? trafficNetworkOf(World world) => world.getSystem<TrafficSystem>()?.network;

/// Line segments (6 floats each) along [path], every [step] metres.
void _segments(TrafficPath path, List<double> out, {double step = 2}) {
  final n = (path.length / step).ceil().clamp(1, 400);
  final a = Vector3.zero(), b = Vector3.zero();
  path.positionAt(0, a);
  for (var k = 1; k <= n; k++) {
    path.positionAt(path.length * k / n, b);
    out.addAll([a.x, a.y, a.z, b.x, b.y, b.z]);
    a.setFrom(b);
  }
}

/// Every [every] metres along [path], a tick pointing the way it runs.
void _ticks(TrafficPath path, List<double> out, {double every = 18, double size = 0.9}) {
  final p = Vector3.zero(), t = Vector3.zero();
  for (var s = every / 2; s < path.length - 1; s += every) {
    path.positionAt(s, p);
    path.tangentAt(s, t);
    final side = Vector3(t.z, 0, -t.x)..scale(size * 0.6);
    final back = Vector3.copy(t)..scale(-size);
    final l = p + back + side, r = p + back - side;
    out.addAll([l.x, l.y, l.z, p.x, p.y, p.z, r.x, r.y, r.z, p.x, p.y, p.z]);
  }
}

/// The lane graph over the scene: every lane and the way it runs, each
/// junction's lights as they show, and the selected junctions' turns
/// (coloured by where they go), their lanes' arrows and their banned
/// turns. Toggle it with the viewport's overlays.
final class TrafficLanesOverlay extends ViewportOverlay {
  @override
  String get id => 'traffic.lanes';

  @override
  String get label => 'Traffic lanes';

  @override
  Dimensions get dimensions => Dimensions.threeD;

  TrafficNetwork? _for;
  Float32List _lanes = Float32List(0);
  int _laneCount = 0;
  final Map<TrafficJunction, Map<TurnKind, (Float32List, int)>> _turns = {};

  static const Color laneColor = Color(0xB34DD0E1);
  static const Map<TurnKind, Color> turnColors = {
    TurnKind.straight: Color(0xFFE0E0E0),
    TurnKind.near: Color(0xFF66BB6A),
    TurnKind.far: Color(0xFFFFA726),
    TurnKind.uTurn: Color(0xFFAB47BC),
  };

  void _build(TrafficNetwork net) {
    _for = net;
    _turns.clear();
    final out = <double>[];
    for (final lane in net.lanes) {
      _segments(lane, out, step: 4);
      _ticks(lane, out);
    }
    _lanes = Float32List.fromList(out);
    _laneCount = out.length ~/ 6;
  }

  Map<TurnKind, (Float32List, int)> _turnsOf(TrafficJunction j) => _turns.putIfAbsent(j, () {
    final byKind = <TurnKind, List<double>>{};
    for (final c in j.connections) {
      _segments(c, byKind.putIfAbsent(c.turn, () => []), step: 1);
      _ticks(c, byKind[c.turn]!, every: c.length, size: 0.6);
    }
    return {for (final e in byKind.entries) e.key: (Float32List.fromList(e.value), e.value.length ~/ 6)};
  });

  @override
  void paint(ViewportOverlayContext context) {
    final net = trafficNetworkOf(context.scope.world);
    if (net == null) return;
    if (!identical(net, _for)) _build(net);
    context.drawLines(
      _lanes,
      _laneCount,
      Paint()
        ..color = laneColor
        ..strokeWidth = 1,
    );
    final at = Vector3.zero(), r = Vector3.zero();
    for (final j in net.junctions) {
      final entity = j.entity;
      final selected = entity != null && context.isSelected(entity);
      final signals = j.signals;
      for (final a in j.approaches) {
        if (a.incoming.isEmpty) continue;
        // Its stop line's middle.
        final road = a.road;
        road.frameAt(a.atRoadEnd ? road.end - (a.stopLine - a.box) : road.start + (a.stopLine - a.box), at, r);
        final screen = context.project(at);
        if (screen == null) continue;
        if (signals != null) {
          final state = j.signalFor(a);
          context.canvas.drawCircle(screen, selected ? 5 : 3.5, Paint()..color = _stateColor(state));
        }
        if (!selected) continue;
        final banned = a.banned;
        final arrows = a.arrows;
        final text = [
          '${a.bearing.toStringAsFixed(0)}°',
          if (arrows.any((m) => m != 0)) 'lanes ${[for (final m in arrows) TrafficMoves.label(m)].join(' | ')}',
          if (banned != 0) 'no ${TrafficMoves.label(banned)}',
        ].join('  ');
        _label(context.canvas, screen + const Offset(8, -6), text, banned != 0 ? const Color(0xFFFF8A80) : const Color(0xFFE0F7FA));
      }
      if (!selected) continue;
      for (final MapEntry(key: kind, value: (points, count)) in _turnsOf(j).entries) {
        context.drawLines(
          points,
          count,
          Paint()
            ..color = turnColors[kind]!
            ..strokeWidth = 1.6,
        );
      }
    }
  }

  static Color _stateColor(SignalState s) => switch (s) {
    SignalState.green => const Color(0xFF22E05A),
    SignalState.amber => const Color(0xFFFFB300),
    SignalState.red => const Color(0xFFFF2A1A),
  };

  static void _label(Canvas canvas, Offset at, String text, Color color) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w600, shadows: const [Shadow(blurRadius: 3)]),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at);
  }
}

/// Where people walk, over the scene: sidewalks, corners round junctions
/// and crossings (brighter), from the traffic network.
final class WalkwaysOverlay extends ViewportOverlay {
  @override
  String get id => 'traffic.walkways';

  @override
  String get label => 'Walkways';

  @override
  Dimensions get dimensions => Dimensions.threeD;

  TrafficNetwork? _for;
  Float32List _ways = Float32List(0), _crossings = Float32List(0);
  int _wayCount = 0, _crossingCount = 0;

  void _build(TrafficNetwork net) {
    _for = net;
    final ways = <double>[], crossings = <double>[];
    final a = Vector3.zero(), b = Vector3.zero();
    for (final w in net.walkways) {
      final out = w.kind == WalkwayKind.crossing ? crossings : ways;
      final n = (w.length / 2).ceil().clamp(1, 300);
      w.positionAt(0, a);
      for (var k = 1; k <= n; k++) {
        w.positionAt(w.length * k / n, b);
        out.addAll([a.x, a.y, a.z, b.x, b.y, b.z]);
        a.setFrom(b);
      }
    }
    _ways = Float32List.fromList(ways);
    _wayCount = ways.length ~/ 6;
    _crossings = Float32List.fromList(crossings);
    _crossingCount = crossings.length ~/ 6;
  }

  @override
  void paint(ViewportOverlayContext context) {
    final net = trafficNetworkOf(context.scope.world);
    if (net == null) return;
    if (!identical(net, _for)) _build(net);
    context
      ..drawLines(
        _ways,
        _wayCount,
        Paint()
          ..color = const Color(0x99B388FF)
          ..strokeWidth = 1,
      )
      ..drawLines(
        _crossings,
        _crossingCount,
        Paint()
          ..color = const Color(0xFFE1BEE7)
          ..strokeWidth = 2,
      );
  }
}
