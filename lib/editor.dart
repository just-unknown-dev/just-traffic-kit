/// The traffic kit in the editor ([TrafficModule]): the Traffic designer
/// with its Road tool and palette, the lane graph and walkways drawn over
/// the scene, and a Junction's roads, arrows, bans, crossings and light
/// phases in its inspector card. Design-time only: import it from the
/// game's debug entry point, never from code a release build reaches.
library;

export 'src/editor/junction_panel.dart';
export 'src/editor/road_tool.dart';
export 'src/editor/traffic_module.dart';
export 'src/editor/traffic_overlays.dart';
