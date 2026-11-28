import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:just_editor_core/just_editor_core.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_game_engine/just_game_engine_3d.dart';
import 'package:just_signals/just_signals.dart';
import 'package:just_world_builder_kit/just_world_builder_kit.dart';

import '../network/traffic_network.dart';
import '../roads/road_drawing.dart';
import '../roads/traffic_components.dart';

/// The tool strip's group for roads.
const String roadsGroup = 'traffic.roads';

/// The kinds of road the Road tool draws.
enum RoadPreset {
  /// Two lanes each way, wide sidewalks, lamps; it outranks streets.
  avenue('Avenue', Icons.add_road),

  /// A lane each way, sidewalks, lamps.
  street('Street', Icons.add_road),

  /// Two lanes the way it is drawn, sidewalks, lamps.
  oneWay('One-way', Icons.arrow_right_alt),

  /// A lane each way, no sidewalks, 80 km/h.
  country('Country road', Icons.landscape),

  /// Three lanes each way and a median, no sidewalks, 100 km/h; it outranks
  /// everything.
  highway('Highway', Icons.speed);

  const RoadPreset(this.label, this.icon);

  /// What its option says.
  final String label;

  /// Its option's icon.
  final IconData icon;

  /// A road of this kind.
  Road3DComponent make() => switch (this) {
    avenue => Road3DComponent(lanesForward: 2, lanesBackward: 2, sidewalkWidth: 3, speedLimit: 16.7, rank: 1, streetLights: 30),
    street => Road3DComponent(streetLights: 30),
    oneWay => Road3DComponent(lanesForward: 2, lanesBackward: 0, streetLights: 30),
    country => Road3DComponent(sidewalkWidth: 0, speedLimit: 22.2, rank: 1),
    highway => Road3DComponent(lanesForward: 3, lanesBackward: 3, median: 2, sidewalkWidth: 0, speedLimit: 27.8, rank: 2),
  };
}

/// What the Road tool would make now: the new road's centre line and
/// edges, the points it snapped to, and where junctions would go.
final class RoadToolPreview {
  RoadToolPreview({required this.line, required this.edges, required this.points, required this.snaps, required this.junctions});

  /// The centre line, sampled.
  final List<Vector3> line;

  /// Its asphalt's two edges, sampled.
  final (List<Vector3>, List<Vector3>) edges;

  /// The points clicked.
  final List<Vector3> points;

  /// Where points snapped, and to what.
  final List<(Vector3, RoadSnapKind)> snaps;

  /// Where it would make junctions.
  final List<Vector3> junctions;
}

/// The Road tool: click points along the ground for a road of the chosen
/// kind; Enter, a double-click, or Escape to drop it. Points near a
/// junction, a road's end or a road snap to it. Finished, the road joins
/// the junctions and road ends it was drawn to, and splits the roads it
/// meets or crosses with junctions there: all one undo step.
class RoadTool extends LevelToolHandler {
  /// A tool making roads in [designer]'s scene.
  RoadTool(this.designer);

  /// Where it makes entities.
  final DesignerToolContext designer;

  /// What it draws.
  final Signal<RoadPreset> preset = Signal(RoadPreset.street, debugLabel: 'roadPreset');

  /// Curved through its points, or straight between them.
  final Signal<bool> curved = Signal(false, debugLabel: 'roadCurved');

  /// What it would make now.
  final Signal<RoadToolPreview?> preview = Signal(null, debugLabel: 'roadPreview');

  /// Its id in the tool strip.
  static const String toolId = 'traffic.road';

  /// A road's top above the ground it is drawn on (+Y is down).
  static const double lift = 0.02;

  final List<Vector3> _points = [];
  final List<RoadSnapKind?> _snapped = [];
  Vector3? _hover;
  RoadSnapKind? _hoverSnap;

  @override
  String get id => toolId;

  @override
  String get label => 'Road';

  @override
  IconData get icon => Icons.add_road;

  @override
  String? get description =>
      'Click points for a road; Enter or a double-click finishes. It joins the junctions and road ends it is drawn to, and splits the roads it meets with junctions';

  @override
  int get order => 40;

  @override
  String get group => roadsGroup;

  @override
  Dimensions get dimensions => Dimensions.threeD;

  /// The points clicked so far, in the world.
  List<Vector3> get points => List.unmodifiable(_points);

  ({List<TrafficRoadInput> roads, List<Vector3> junctions, List<bool> curved}) _city() {
    final g = TrafficNetwork.gather(designer.world);
    return (
      roads: g.roads,
      junctions: [for (final j in g.junctions) j.centre],
      curved: [for (final r in g.roads) r.entity?.getComponent<Spline3DComponent>()?.interpolation != SplineInterpolation.linear],
    );
  }

  /// [p] (on the ground) where it snaps, lifted to a road's top when it
  /// snaps to nothing.
  (Vector3, RoadSnapKind?) _snap(Vector3 p) {
    final city = _city();
    final s = RoadDrawing.snap(p, roads: city.roads, junctions: city.junctions);
    if (s != null) return (s.at, s.kind);
    return (Vector3(p.x, p.y - lift, p.z), null);
  }

  void _show() {
    final pts = [..._points, ?_hover];
    if (pts.isEmpty) {
      preview.value = null;
      return;
    }
    final city = _city();
    final plan = pts.length < 2
        ? null
        : RoadDrawing.plan(points: pts, curved: curved.value, roads: city.roads, curvedRoads: city.curved, junctions: city.junctions);
    final line = pts.length < 2 ? pts : [for (final piece in plan!.road) ...piece.points];
    final half = preset.value.make().halfAsphalt;
    final left = <Vector3>[], right = <Vector3>[];
    for (var i = 0; i < line.length; i++) {
      final a = line[math.max(0, i - 1)], b = line[math.min(line.length - 1, i + 1)];
      final t = Vector3(b.x - a.x, 0, b.z - a.z);
      if (t.lengthSquared < 1e-9) continue;
      t.normalize();
      final side = Vector3(t.z, 0, -t.x)..scale(half);
      left.add(line[i] - side);
      right.add(line[i] + side);
    }
    preview.value = RoadToolPreview(
      line: line,
      edges: (left, right),
      points: List.of(_points),
      snaps: [
        for (var i = 0; i < _points.length; i++)
          if (_snapped[i] case final kind?) (_points[i], kind),
        if (_hover != null && _hoverSnap != null) (_hover!, _hoverSnap!),
      ],
      junctions: plan?.junctions ?? const [],
    );
  }

  @override
  bool onPointerDown(ToolContext context) {
    final space = context.space;
    if (space == null) return false;
    if (_points.length >= 2 && context.isDoubleClick) {
      _finish(context);
      return true;
    }
    final (p, kind) = _snap(space.snappedSurface().position);
    // The second click of a double-click adds nothing.
    if (_points.isNotEmpty && (_points.last - p).lengthSquared < 1e-4) return true;
    _points.add(p);
    _snapped.add(kind);
    _show();
    return true;
  }

  @override
  void onPointerHover(ToolContext context) {
    final space = context.space;
    if (space == null || _points.isEmpty) return;
    final (p, kind) = _snap(space.snappedSurface().position);
    _hover = p;
    _hoverSnap = kind;
    _show();
  }

  @override
  bool onKey(LogicalKeyboardKey key, ToolContext context) {
    if (_points.isEmpty) return false;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _finish(context);
      return true;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _points.removeLast();
      _snapped.removeLast();
      _show();
      return true;
    }
    if (key == LogicalKeyboardKey.escape) {
      _reset();
      return true;
    }
    return false;
  }

  void _finish(ToolContext context) {
    if (_points.length < 2) {
      context.controller.setStatus('A road needs two points or more');
      return;
    }
    final made = draw(designer, _points, preset.value.make(), curved: curved.value);
    _reset();
    context.controller.setStatus(
      '${preset.value.label}: ${made.pieces} piece${made.pieces == 1 ? '' : 's'}'
      '${made.junctions > 0 ? ', ${made.junctions} junction${made.junctions == 1 ? '' : 's'}' : ''}'
      '${made.split > 0 ? ', ${made.split} road${made.split == 1 ? '' : 's'} split' : ''}',
    );
  }

  /// Draws a road through [points] (in the world) like [road] in
  /// [designer]'s scene: its pieces, the roads it splits and the junctions
  /// it makes, as one undo step. Returns how many of each.
  static ({int pieces, int junctions, int split}) draw(
    DesignerToolContext designer,
    List<Vector3> points,
    Road3DComponent road, {
    bool curved = false,
  }) {
    final world = designer.world;
    final codec = designer.scope.codec;
    final g = TrafficNetwork.gather(world);
    final plan = RoadDrawing.plan(
      points: points,
      curved: curved,
      roads: g.roads,
      curvedRoads: [for (final r in g.roads) r.entity?.getComponent<Spline3DComponent>()?.interpolation != SplineInterpolation.linear],
      junctions: [for (final j in g.junctions) j.centre],
    );
    final specs = <EntitySpec>[];
    List<Component> solid() => [
      Collider3DComponent(shape: Collider3DShape.matchShape),
      RigidBody3DComponent(bodyType: Body3DType.static, friction: 1.0),
    ];
    List<Component> spline(RoadPiece piece) {
      final origin = piece.points.first;
      return [
        TransformComponent(position: Vector3.copy(origin)),
        Spline3DComponent(
          points: [for (final p in piece.points) SplinePoint(position: p - origin)],
          interpolation: piece.curved ? SplineInterpolation.catmullRom : SplineInterpolation.linear,
        ),
      ];
    }

    for (final piece in plan.road) {
      final json = codec.encode(road)!;
      specs.add(
        EntitySpec(
          name: designer.uniqueName('Road'),
          componentsJson: codec.encodeAll([...spline(piece), codec.decode(json)!, ...solid()]),
          codec: codec,
        ),
      );
    }
    final removed = <Entity>[];
    for (final split in plan.splits) {
      final source = g.roads[split.road];
      final entity = source.entity;
      if (entity == null) continue;
      removed.add(entity);
      final parentId = entity.getComponent<ParentComponent>()?.parentId;
      final parent = parentId == null ? null : world.getEntity(parentId);
      // Everything else it has (its body, collider...) goes with each piece.
      final others = [
        for (final c in entity.components)
          if (c is! TransformComponent && c is! Spline3DComponent && c is! Road3DComponent && c is! ParentComponent && c is! ChildrenComponent) c,
      ];
      for (final (k, piece) in split.pieces.indexed) {
        final copy = codec.decode(codec.encode(source.road)!)! as Road3DComponent;
        // A cut end is a new junction's: its own crossing and arrows.
        if (!piece.keepsStart) {
          copy
            ..crosswalkAtStart = true
            ..arrowsAtStart = [];
        }
        if (!piece.keepsEnd) {
          copy
            ..crosswalkAtEnd = true
            ..arrowsAtEnd = [];
        }
        specs.add(
          EntitySpec(
            name: designer.uniqueName('${entity.name ?? 'Road'} ${k + 1}'),
            componentsJson: codec.encodeAll([...spline(piece), copy, ...others]),
            codec: codec,
            parentName: parent?.name,
          ),
        );
      }
    }
    for (final at in plan.junctions) {
      specs.add(
        EntitySpec(
          name: designer.uniqueName('Junction'),
          componentsJson: codec.encodeAll([TransformComponent(position: Vector3.copy(at)), Junction3DComponent(), ...solid()]),
          codec: codec,
        ),
      );
    }
    designer.history.push(
      CompositeCommand(
        label: 'Draw a road',
        commands: [
          if (removed.isNotEmpty)
            DeleteEntitiesCommand(
              label: 'Remove the roads it splits',
              world: world,
              sceneState: designer.sceneState,
              entities: removed,
              codec: codec,
            ),
          CreateEntitiesCommand(
            label: 'Make the road',
            world: world,
            sceneState: designer.sceneState,
            specs: specs,
            onCreated: (created) {
              if (created.isNotEmpty) designer.sceneState.selectEntity(created.first);
            },
          ),
        ],
      ),
    );
    designer.sceneState
      ..markDirty()
      ..refresh();
    return (pieces: plan.road.length, junctions: plan.junctions.length, split: removed.length);
  }

  void _reset() {
    _points.clear();
    _snapped.clear();
    _hover = null;
    _hoverSnap = null;
    preview.value = null;
  }

  @override
  void onDeactivate() => _reset();

  @override
  Widget? buildOptions(BuildContext context, ToolOptionsContext options) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SignalBuilder<RoadPreset>(
        signal: preset,
        builder: (context, value, _) => PopupMenuButton<RoadPreset>(
          tooltip: 'What kind of road',
          initialValue: value,
          color: EditorTheme.menuBg,
          position: PopupMenuPosition.over,
          onSelected: (v) {
            preset.value = v;
            _show();
          },
          itemBuilder: (context) => [
            for (final p in RoadPreset.values) editorMenuItem(p, p.label, icon: p.icon),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(value.label, style: TextStyle(color: EditorTheme.textSecondary, fontSize: 11)),
          ),
        ),
      ),
      const SizedBox(width: 8),
      SignalBuilder<bool>(
        signal: curved,
        builder: (context, value, _) => EditorSegmented<bool>(
          value: value,
          options: const [(false, 'Straight'), (true, 'Curved')],
          onChanged: (v) {
            curved.value = v;
            _show();
          },
        ),
      ),
    ],
  );
}

/// What the Road tool would make, over the level as it is drawn: the road's
/// band, its points, what they snap to, and the junctions it would make.
class RoadToolPreviewOverlay extends DesignerOverlay {
  /// A preview of the tools [tools] gives.
  RoadToolPreviewOverlay(this.tools);

  /// The tools now open.
  final List<LevelToolHandler> Function() tools;

  @override
  GizmoKind? get gizmoKind => null;

  @override
  String get id => 'traffic.roadPreview';

  @override
  String get label => 'Road preview';

  @override
  IconData get icon => Icons.add_road;

  @override
  Dimensions get dimensions => Dimensions.threeD;

  @override
  void paint(OverlayPaintContext context) {
    final active = context.controller.toolId.value;
    RoadToolPreview? preview;
    for (final tool in tools()) {
      if (tool is RoadTool && tool.id == active) preview = tool.preview.value;
    }
    if (preview == null) return;
    final view = context.draw.camera;
    final canvas = context.draw.canvas;
    void polyline(List<Vector3> points, Paint paint) {
      Offset? last;
      for (final p in points) {
        final s = view.projectToScreen(p);
        if (s != null && last != null) canvas.drawLine(last, s, paint);
        last = s;
      }
    }

    final edge = Paint()
      ..color = const Color(0xFFFFCA28)
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    polyline(preview.line, Paint()
      ..color = const Color(0x99FFCA28)
      ..strokeWidth = 1);
    polyline(preview.edges.$1, edge);
    polyline(preview.edges.$2, edge);
    for (final p in preview.points) {
      final s = view.projectToScreen(p);
      if (s != null) canvas.drawCircle(s, 3, Paint()..color = const Color(0xFFFFCA28));
    }
    for (final (p, kind) in preview.snaps) {
      final s = view.projectToScreen(p);
      if (s == null) continue;
      final ring = Paint()
        ..color = const Color(0xFF4DD0E1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      switch (kind) {
        case RoadSnapKind.junction:
          canvas.drawCircle(s, 9, ring);
        case RoadSnapKind.end:
          canvas.drawRect(Rect.fromCenter(center: s, width: 14, height: 14), ring);
        case RoadSnapKind.onRoad:
          canvas.drawPath(
            Path()
              ..moveTo(s.dx, s.dy - 8)
              ..lineTo(s.dx + 8, s.dy)
              ..lineTo(s.dx, s.dy + 8)
              ..lineTo(s.dx - 8, s.dy)
              ..close(),
            ring,
          );
      }
    }
    for (final j in preview.junctions) {
      final s = view.projectToScreen(j);
      if (s != null) {
        canvas
          ..drawCircle(s, 7, Paint()..color = const Color(0xCC66BB6A))
          ..drawCircle(
            s,
            7,
            Paint()
              ..color = Colors.white
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2,
          );
      }
    }
  }
}
