import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:just_editor_core/just_editor_core.dart';
import 'package:just_game_engine/just_game_engine.dart';

import '../network/traffic_network.dart';
import '../network/traffic_path.dart';
import '../network/traffic_signals.dart';
import '../roads/traffic_components.dart';
import 'traffic_overlays.dart';

/// The edits a Junction's card makes, apart from the card: what its roads'
/// lanes may do now, turns banned and unbanned, arrows set, its lights'
/// phases made editable and changed.
abstract final class JunctionEdits {
  /// The moves ([TrafficMoves]) each of [a]'s incoming lanes has now,
  /// innermost first: its arrows, or what was picked for it.
  static List<int> laneMoves(TrafficApproach a, DrivingSide side) => [
    for (final lane in a.incoming) lane.next.fold(0, (m, c) => m | TrafficMoves.of(c.turn, side)),
  ];

  /// A bearing as saved: to a tenth of a degree.
  static double savedBearing(double bearing) => (bearing * 10).roundToDouble() / 10;

  /// Bans or unbans [move] from [a] at [junction].
  static void toggleBan(Junction3DComponent junction, TrafficApproach a, int move) {
    final bans = [...junction.bans];
    final i = bans.indexWhere((b) => TrafficBearing.apart(b.bearing, a.bearing) <= TrafficBearing.reach);
    final now = i < 0 ? 0 : bans[i].moves;
    if (i >= 0) bans.removeAt(i);
    final next = now ^ move;
    if (next != 0) bans.add(TrafficRoadMoves(savedBearing(a.bearing), next));
    junction.bans = bans;
  }

  /// Turns [move] on or off for [a]'s incoming lane [lane]; its other lanes
  /// keep what they have now ([laneMoves]).
  static void toggleArrow(TrafficApproach a, int lane, int move, DrivingSide side) {
    final arrows = laneMoves(a, side);
    arrows[lane] ^= move;
    if (a.atRoadEnd) {
      a.road.comp.arrowsAtEnd = arrows;
    } else {
      a.road.comp.arrowsAtStart = arrows;
    }
  }

  /// Lets [a]'s lanes be picked for again.
  static void autoArrows(TrafficApproach a) {
    if (a.atRoadEnd) {
      a.road.comp.arrowsAtEnd = [];
    } else {
      a.road.comp.arrowsAtStart = [];
    }
  }

  /// [j]'s lights' phases as they run now, as phases by hand.
  static List<TrafficLightPhase> phasesOf(TrafficJunction j, DrivingSide side) {
    final signals = j.signals;
    if (signals == null) return const [];
    return [
      for (final p in signals.phases)
        TrafficLightPhase(
          green: p.green,
          moves: [
            for (final MapEntry(key: index, value: bits) in p.moves.entries)
              TrafficRoadMoves(
                savedBearing(j.approaches[index].bearing),
                TurnKind.values.fold(0, (m, k) => bits & SignalPhase.bit(k) != 0 ? m | TrafficMoves.of(k, side) : m),
              ),
          ],
        ),
    ];
  }

  /// Turns [move] on or off for the road at [bearing] in phase [phase].
  static void togglePhaseMove(Junction3DComponent junction, int phase, double bearing, int move) {
    final phases = [...junction.phases];
    final p = phases[phase];
    final moves = [...p.moves];
    final i = moves.indexWhere((m) => TrafficBearing.apart(m.bearing, bearing) <= TrafficBearing.reach);
    final now = i < 0 ? 0 : moves[i].moves;
    if (i >= 0) moves.removeAt(i);
    final next = now ^ move;
    if (next != 0) moves.add(TrafficRoadMoves(savedBearing(bearing), next));
    phases[phase] = p.copyWith(moves: moves);
    junction.phases = phases;
  }
}

/// A road's bearing in words: the nearest of eight compass points, by +Z
/// as 0°.
String bearingName(double bearing) {
  const names = ['0°', '45°', '90°', '135°', '180°', '225°', '270°', '315°'];
  return names[((bearing / 45).round()) % 8];
}

/// Under a Junction's fields: its roads (each lane's arrows, its banned
/// turns, its crossing) and, under lights, its phases by hand with their
/// timeline. Every change is one undo step. Read again as the traffic
/// system builds the junction again.
class JunctionPanel extends StatefulWidget {
  /// The panel of [junction].
  const JunctionPanel({super.key, required this.junction});

  /// The junction.
  final Junction3DComponent junction;

  /// A few words for the card's header: its control as worked out, its
  /// roads, and what is set by hand.
  static String summaryOf(Junction3DComponent j) {
    final live = j.live;
    final control = live?.control ?? j.control;
    final bans = j.bans.fold(0, (n, b) => n + _bits(b.moves));
    return [
      _controlName(control),
      if (live != null) '${live.approaches.length} roads',
      if (j.phases.isNotEmpty) '${j.phases.length} phases by hand',
      if (bans > 0) '$bans banned',
    ].join(' · ');
  }

  static int _bits(int m) => [1, 2, 4, 8].where((b) => m & b != 0).length;

  static String _controlName(JunctionControl c) => switch (c) {
    JunctionControl.auto => 'auto',
    JunctionControl.lights => 'lights',
    JunctionControl.stop => 'stop',
    JunctionControl.giveWay => 'give way',
    JunctionControl.allWayStop => 'all-way stop',
    JunctionControl.uncontrolled => 'no signs',
  };

  @override
  State<JunctionPanel> createState() => _JunctionPanelState();
}

class _JunctionPanelState extends State<JunctionPanel> {
  Timer? _tick;
  Object? _seen;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      final live = widget.junction.live;
      // Built again, or its lights moving on (in Play).
      final now = (live, live?.signals?.phase);
      if (now != _seen) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _edit(EditorScope? scope, List<Component> components, String label, void Function() change) {
    if (scope == null) {
      change();
    } else {
      final edit = ComponentEdit.beginAll(scope, components);
      change();
      edit.commit(label);
    }
    setState(() {});
  }

  static const _moves = [(TrafficMoves.left, 'L'), (TrafficMoves.straight, 'S'), (TrafficMoves.right, 'R'), (TrafficMoves.uTurn, 'U')];

  TextStyle get _body => TextStyle(color: EditorTheme.textSecondary, fontSize: 10.5, height: 1.4);
  TextStyle get _head => TextStyle(color: EditorTheme.textPrimary, fontSize: 11, fontWeight: FontWeight.w600);

  @override
  Widget build(BuildContext context) {
    final scope = EditorScopeProvider.maybeOf(context);
    final j = widget.junction;
    final live = j.live;
    _seen = (live, live?.signals?.phase);
    if (live == null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: EditorMetrics.gapMd),
        child: Text("Its roads show once the scene's traffic system has built it (TrafficKit.systems in the game's systems).", style: _body),
      );
    }
    final world = scope?.world;
    final side = (world == null ? null : trafficNetworkOf(world))?.side ?? DrivingSide.right;
    final approaches = [...live.approaches]..sort((a, b) => a.bearing.compareTo(b.bearing));
    return Padding(
      padding: EdgeInsets.only(top: EditorMetrics.gapMd, bottom: EditorMetrics.gapSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Roads', style: _head),
          for (final a in approaches) _road(scope, a, side),
          if (live.control == JunctionControl.lights) ...[
            SizedBox(height: EditorMetrics.gapLg),
            _lights(scope, live, side, approaches),
          ],
        ],
      ),
    );
  }

  Widget _chips(String keyPrefix, int selected, void Function(int move) onTap, {Color? color, int available = TrafficMoves.all}) => Wrap(
    spacing: 3,
    children: [
      for (final (move, letter) in _moves)
        if (available & move != 0)
          EditorChip(
            key: Key('$keyPrefix-$letter'),
            label: letter,
            selected: selected & move != 0,
            color: color,
            onTap: () => onTap(move),
          ),
    ],
  );

  Widget _road(EditorScope? scope, TrafficApproach a, DrivingSide side) {
    final j = widget.junction;
    final road = a.road.comp;
    final name = a.road.entity?.name ?? 'Road';
    final lanes = JunctionEdits.laneMoves(a, side);
    final custom = road.arrowsAt(atEnd: a.atRoadEnd).any((m) => m != 0);
    return Padding(
      padding: EdgeInsets.only(top: EditorMetrics.gapMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('${bearingName(a.bearing)}  $name', style: _body.copyWith(color: EditorTheme.textPrimary))),
              EditorChip(
                key: Key('crossing-${a.index}'),
                label: 'Crossing',
                selected: road.crosswalkAt(atEnd: a.atRoadEnd),
                tooltip: 'A zebra crossing over this road here',
                onTap: () => _edit(scope, [road], 'Crossing', () {
                  if (a.atRoadEnd) {
                    road.crosswalkAtEnd = !road.crosswalkAtEnd;
                  } else {
                    road.crosswalkAtStart = !road.crosswalkAtStart;
                  }
                }),
              ),
            ],
          ),
          if (a.incoming.isNotEmpty) ...[
            SizedBox(height: EditorMetrics.gapSm),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(custom ? 'Lanes (by hand)' : 'Lanes', style: _body),
                for (var i = 0; i < lanes.length; i++)
                  _chips('arrow-${a.index}-$i', lanes[i], (move) => _edit(scope, [road], 'Lane arrows', () => JunctionEdits.toggleArrow(a, i, move, side))),
                if (custom)
                  EditorIconButton(
                    icon: Icons.auto_fix_high,
                    tooltip: 'Pick its lanes again',
                    onTap: () => _edit(scope, [road], 'Lane arrows', () => JunctionEdits.autoArrows(a)),
                  ),
              ],
            ),
            SizedBox(height: EditorMetrics.gapSm),
            Row(
              children: [
                Text('Banned  ', style: _body),
                _chips('ban-${a.index}', a.banned, (move) => _edit(scope, [j], 'Banned turns', () => JunctionEdits.toggleBan(j, a, move)), color: EditorTheme.error),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _lights(EditorScope? scope, TrafficJunction live, DrivingSide side, List<TrafficApproach> approaches) {
    final j = widget.junction;
    final signals = live.signals;
    final children = <Widget>[Text('Lights', style: _head), SizedBox(height: EditorMetrics.gapSm)];
    if (j.phases.isEmpty) {
      children.addAll([
        Text(
          '${signals?.phases.length ?? 0} phases, ${j.phasing == LightPhasing.pairs ? 'facing roads together' : 'one road at a time'}, '
          '${j.greenTime.toStringAsFixed(0)} s green each.',
          style: _body,
        ),
        SizedBox(height: EditorMetrics.gapSm),
        Align(
          alignment: Alignment.centerLeft,
          child: EditorButton(
            key: const Key('phases-by-hand'),
            label: 'Edit phases by hand',
            icon: Icons.tune,
            onPressed: () => _edit(scope, [j], 'Light phases', () => j.phases = JunctionEdits.phasesOf(live, side)),
          ),
        ),
      ]);
    } else {
      for (var k = 0; k < j.phases.length; k++) {
        final phase = j.phases[k];
        children.add(
          Padding(
            padding: EdgeInsets.only(top: EditorMetrics.gapSm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('Phase ${k + 1}', style: _body.copyWith(color: EditorTheme.textPrimary)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: EditorSlider(
                        value: phase.green,
                        min: 2,
                        max: 60,
                        step: 1,
                        unit: ' s',
                        onChanged: (_) {},
                        onChangeEnd: (v) => _edit(scope, [j], 'Phase green', () {
                          final phases = [...j.phases];
                          phases[k] = phases[k].copyWith(green: v);
                          j.phases = phases;
                        }),
                      ),
                    ),
                    EditorIconButton(
                      icon: Icons.arrow_upward,
                      tooltip: 'Earlier',
                      onTap: k == 0
                          ? null
                          : () => _edit(scope, [j], 'Phase order', () {
                              final phases = [...j.phases];
                              phases.insert(k - 1, phases.removeAt(k));
                              j.phases = phases;
                            }),
                    ),
                    EditorIconButton(
                      icon: Icons.close,
                      tooltip: 'Remove this phase',
                      onTap: () => _edit(scope, [j], 'Remove a phase', () => j.phases = [...j.phases]..removeAt(k)),
                    ),
                  ],
                ),
                for (final a in approaches)
                  if (a.incoming.isNotEmpty)
                    Row(
                      children: [
                        SizedBox(width: 64, child: Text(bearingName(a.bearing), style: _body)),
                        _chips(
                          'phase-$k-${a.index}',
                          phase.moves.where((m) => TrafficBearing.apart(m.bearing, a.bearing) <= TrafficBearing.reach).fold(0, (n, m) => n | m.moves),
                          (move) => _edit(scope, [j], 'Phase moves', () => JunctionEdits.togglePhaseMove(j, k, a.bearing, move)),
                          color: EditorTheme.success,
                          available: JunctionEdits.laneMoves(a, side).fold(0, (n, m) => n | m),
                        ),
                      ],
                    ),
              ],
            ),
          ),
        );
      }
      children.addAll([
        SizedBox(height: EditorMetrics.gapSm),
        Row(
          children: [
            EditorButton(
              key: const Key('add-phase'),
              label: 'Add a phase',
              icon: Icons.add,
              onPressed: () => _edit(scope, [j], 'Add a phase', () => j.phases = [...j.phases, TrafficLightPhase(green: j.greenTime)]),
            ),
            SizedBox(width: EditorMetrics.gapMd),
            EditorButton(
              label: 'Automatic again',
              icon: Icons.auto_mode,
              onPressed: () => _edit(scope, [j], 'Light phases', () => j.phases = []),
            ),
          ],
        ),
      ]);
    }
    if (signals != null && signals.phases.isNotEmpty) {
      children.addAll([
        SizedBox(height: EditorMetrics.gapMd),
        SizedBox(height: 26, child: CustomPaint(painter: _Timeline(signals))),
        Text('A cycle of ${signals.cycle.toStringAsFixed(0)} s: green, amber, all red, phase by phase.', style: _body),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }
}

/// A light's cycle as a bar: each phase's green, amber and all-red, its
/// number, and where the cycle is now.
class _Timeline extends CustomPainter {
  _Timeline(this.signals) : time = signals.time;

  final TrafficSignals signals;
  final double time;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / math.max(1e-6, signals.cycle);
    final bar = Rect.fromLTWH(0, 4, size.width, size.height - 12);
    for (var k = 0; k < signals.phases.length; k++) {
      final x0 = signals.startOf(k) * scale;
      final g = signals.phases[k].green * scale, a = signals.amber * scale, r = signals.allRed * scale;
      canvas
        ..drawRect(Rect.fromLTWH(x0, bar.top, g, bar.height), Paint()..color = const Color(0xFF2E9E50))
        ..drawRect(Rect.fromLTWH(x0 + g, bar.top, a, bar.height), Paint()..color = const Color(0xFFE0A21B))
        ..drawRect(Rect.fromLTWH(x0 + g + a, bar.top, r, bar.height), Paint()..color = const Color(0xFF9E2A20));
      final label = TextPainter(
        text: TextSpan(text: '${k + 1}', style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(canvas, Offset(x0 + 3, bar.top + (bar.height - label.height) / 2));
    }
    final x = time * scale;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height - 4), Paint()
      ..color = Colors.white
      ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_Timeline old) => old.time != time || !identical(old.signals, signals);
}
