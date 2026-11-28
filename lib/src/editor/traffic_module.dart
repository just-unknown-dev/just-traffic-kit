import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_editor_core/just_editor_core.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';

import '../drive/traffic_cars.dart';
import '../drive/traffic_system.dart';
import '../roads/traffic_components.dart';
import 'junction_panel.dart';
import 'road_tool.dart';
import 'traffic_overlays.dart';

/// The traffic kit in the editor:
///
/// - a Level Designer kit for 3-D scenes ("Traffic" in its switch) with the
///   Road tool (avenues, streets, one-way, country roads, highways, joined,
///   split and given junctions as they are drawn) and palette pieces: the
///   level's Traffic settings and junctions of each control;
/// - overlays in every viewport: the lane graph (lanes, lights, a selected
///   junction's turns, arrows and bans) and the walkways;
/// - in a Junction's inspector card: its roads, each lane's arrows, banned
///   turns, crossings, and its lights' phases with a timeline; a Road's and
///   the Traffic settings' summaries;
/// - icons in the scene tree, and a marker for junctions.
///
/// Design-time only: import `package:just_traffic_kit/editor.dart` from the
/// game's debug entry point.
class TrafficModule extends EditorModule {
  final List<LevelToolHandler> _tools = [];

  @override
  String get id => 'just_traffic_kit';

  @override
  String get name => 'Traffic';

  @override
  IconData? get icon => Icons.traffic;

  static const Color _color = Color(0xFFE0A21B);
  static const String _category = 'Traffic';

  @override
  List<ToolGroup> get toolGroups => const [ToolGroup(id: roadsGroup, label: 'ROADS', order: 14)];

  @override
  List<LevelToolHandler> createTools(DesignerToolContext context) {
    _tools
      ..clear()
      ..add(RoadTool(context));
    return List.of(_tools);
  }

  @override
  List<DesignerOverlay> get overlays => [RoadToolPreviewOverlay(() => _tools)];

  @override
  List<ViewportOverlay> get viewportOverlays => [TrafficLanesOverlay(), WalkwaysOverlay()];

  @override
  List<PrefabDefinition> get prefabs => [
    _prefab('traffic_settings', 'Traffic', Icons.directions_car, "The level's traffic: which side it keeps to, its cars, how many.", (at) => [
      TransformComponent(),
      TrafficSettings3DComponent(),
    ]),
    for (final (control, name, icon, text) in const [
      (JunctionControl.auto, 'Junction', Icons.traffic, 'Where roads meet: its control picked from its roads.'),
      (JunctionControl.lights, 'Junction (lights)', Icons.traffic, 'Traffic lights: facing roads go together.'),
      (JunctionControl.allWayStop, 'Junction (all-way stop)', Icons.pan_tool, 'Every road stops; first come, first served.'),
      (JunctionControl.stop, 'Junction (stop)', Icons.do_not_disturb_on, 'The lower roads stop, then give way.'),
      (JunctionControl.giveWay, 'Junction (give way)', Icons.change_history, 'The lower roads give way.'),
    ])
      _prefab('junction_${control.name}', name, icon, text, (at) => [
        TransformComponent(position: at.position + Vector3(0, -RoadTool.lift, 0)),
        Junction3DComponent(control: control),
        Collider3DComponent(shape: Collider3DShape.matchShape),
        RigidBody3DComponent(bodyType: Body3DType.static, friction: 1.0),
      ]),
  ];

  static PrefabDefinition _prefab(
    String id,
    String name,
    IconData icon,
    String description,
    List<Component> Function(SurfacePoint at) buildAt,
  ) => PrefabDefinition(
    id: 'traffic_$id',
    name: name,
    category: _category,
    icon: icon,
    color: _color,
    description: description,
    placement: PrefabPlacement.point,
    dimensions: Dimensions.threeD,
    namePrefix: name.replaceAll(RegExp(r'[^A-Za-z]'), ''),
    buildAt: buildAt,
    build: (position, size) => buildAt(SurfacePoint(Vector3(position.dx, 0, position.dy), Vector3(0, -1, 0))),
  );

  @override
  List<ComponentEditorExtras> get componentExtras => [
    ComponentEditorExtras(
      type: 'Junction3DComponent',
      summary: (c) => JunctionPanel.summaryOf(c as Junction3DComponent),
      section: (context, c) => JunctionPanel(junction: c as Junction3DComponent),
    ),
    ComponentEditorExtras(
      type: 'Road3DComponent',
      summary: (c) {
        final r = c as Road3DComponent;
        final ways = r.lanesBackward == 0 || r.lanesForward == 0 ? 'one-way' : '${r.lanesForward}+${r.lanesBackward}';
        return '$ways · ${(r.speedLimit * 3.6).round()} km/h';
      },
    ),
    ComponentEditorExtras(
      type: 'TrafficSettings3DComponent',
      summary: (c) {
        final s = c as TrafficSettings3DComponent;
        return '${s.vehicles.length} vehicle${s.vehicles.length == 1 ? '' : 's'} · keep ${s.drivingSide.name}${s.lightsOn ? ' · lights on' : ''}';
      },
      section: (context, c) => const _TrafficStats(),
    ),
  ];

  @override
  List<EntityIcon> get entityIcons => [
    EntityIcon(
      id: 'traffic',
      order: 44,
      of: (e) {
        if (e.hasComponent<Junction3DComponent>()) return Icons.traffic;
        if (e.hasComponent<Road3DComponent>()) return Icons.add_road;
        if (e.hasComponent<TrafficSettings3DComponent>()) return Icons.directions_car;
        if (e.hasComponent<TrafficObstacle3DComponent>()) return Icons.report;
        return null;
      },
    ),
  ];

  @override
  List<EditorMarker> get markers => const [
    EditorMarker(id: 'trafficJunction', components: [Junction3DComponent], icon: Icons.traffic, color: _color),
  ];
}

/// Under the Traffic settings: the roads, and in Play the cars, how many on
/// physics, and what the traffic costs a step. Read again twice a second.
class _TrafficStats extends StatefulWidget {
  const _TrafficStats();

  @override
  State<_TrafficStats> createState() => _TrafficStatsState();
}

class _TrafficStatsState extends State<_TrafficStats> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = EditorScopeProvider.maybeOf(context);
    final world = scope?.world;
    final system = world?.getSystem<TrafficSystem>();
    final net = system?.network;
    final String text;
    if (system == null) {
      text = 'The game adds no TrafficSystem: add TrafficKit.systems(engine) to its systems.';
    } else if (net == null) {
      text = 'No roads yet.';
    } else {
      final cars = system.cars;
      final physics = cars.where((e) => e.getComponent<TrafficCar3DComponent>()!.car.mode.name == 'physics').length;
      final ms = (world!.stats['systemTimesMs'] as Map?)?['TrafficSystem'];
      text =
          '${net.roads.length} roads · ${net.lanes.length} lanes (${(net.laneLength / 1000).toStringAsFixed(1)} km) · '
          '${net.junctions.where((j) => j.comp != null).length} junctions · ${net.walkways.length} walkways\n'
          '${cars.isEmpty ? 'Cars come in Play.' : '${cars.length} cars, $physics on physics${ms is num ? ' · ${ms.toStringAsFixed(2)} ms a step' : ''}'}';
    }
    return Padding(
      padding: EdgeInsets.only(top: EditorMetrics.gapMd, bottom: EditorMetrics.gapSm),
      child: Text(text, style: TextStyle(color: EditorTheme.textSecondary, fontSize: 10.5, height: 1.45)),
    );
  }
}
