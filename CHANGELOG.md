# Changelog

## Unreleased

Requires just_game_engine 2.3.0.

### Added

- `TrafficNetwork.route`: the quickest way to drive between two places, by the lanes and turns there are, as a `TrafficRoute`. The engine's map shows it: `TrafficSystem` is the `MapRouter` of `world.guide`, so a waypoint on the map gets a way along the roads. In a city of 1,200 roads it takes 2 ms.

### Changed

- A road or a junction is one draw, and one for its shadow, however many colours it has: they are in its vertices. Until now each colour was a draw of its own.
- Lamp posts and signs are drawn as far off as their lamps, 500 m (further through a narrower view); beyond, they are a fraction of a pixel across.
- A straight street is a few cross-sections rather than twelve for each of its spline's segments, to draw, to collide with and to drive along; a bend has as many as it needs to stay within a millimetre.
- A city's roads are built in less than half the time.
- The roads are looked over for changes a few each step rather than all of them every step. A road changed while the game runs is built again within half a second; at once while it is paused, and when a road or a junction comes, goes or is switched on or off.

### Fixed

- Cars someone else destroyed (a level cleared, a game that took a wreck away) are let go: they were taken out of the pool and spawned again, or driven on, and that threw.
- A road moved in the same step as the floating origin is built again.
- The cars are there as a level begins. Their prefabs and models are read with it, by `SceneLoader.loadAsset` and as the editor opens the scene; they were read once the level played. `TrafficKit.ready` reads the models too, for a level made in code.

## 0.2.0-beta.1

Requires just_world_builder_kit ^0.4.0-beta.1.

### Added

- `CarLights3DComponent`: where a car's head and tail lights are and how big they glow (the left ones; the right ones mirror them). A car whose lamps sit back from the ends of its collider (a rounded nose, lamps in the wings) carries one in its prefab. Without it they go at the ends of its collider's box, as before.

### Fixed

- Roads, junctions and sidewalks take the sun and its shadows. Their triangles were wound back to front for the renderer (its front is the side a triangle's right-handed normal points to, as the engine's `MeshBuilder` winds shapes), so the double-sided road was drawn from its back: lit from below, it got no sun, and no building, tree, car or person cast a shadow on it. The lamps' quads are wound the same way now too. What physics collides with is unchanged.
- Cars on physics no longer cut their turns. They steered by pure pursuit from their middle, a formula for the rear axle, so their backs swung in: 0.7 m into a right turn at a 4 m kerb corner, a long car's side over the kerb and into people waiting there. They steer from the rear axle now (`TrafficCar3DComponent.rearAxle`, from the wheeled vehicle's rear wheels): 0.1 m in a right turn, nothing in a left one.

## 0.1.0-beta.1

### Added

- **Roads and junctions.**
  - `Road3DComponent` sits on a world builder spline: lanes each way, median, sidewalks, kerb, speed limit and rank. It draws its asphalt, kerbs, sidewalks, lines, stop lines and zebra crossings, and collides as that shape.
  - `Junction3DComponent` takes the road ends that lie at it. Its box allows for its widest road and a kerb corner radius. Its control is lights (phases of facing roads or one road at a time, with green, amber, all-red and an offset), stop, give way, all-way stop or uncontrolled, or auto, picked from its roads. It draws its rounded asphalt, corner sidewalks, and its lights or signs.
  - Two road ends meeting with no junction join; any other end is a dead end where cars turn round.
- **`TrafficNetwork`**, built from a world's roads and junctions:
  - lanes along roads, and connections through junctions (straight, near and far turns, with the lanes each turn may start from);
  - crossing and merging points, and who gives way at each;
  - stop lines, crossings and lights (`TrafficSignals`).
  - `DrivingSide` decides keep right or keep left.
  - walkways for people: sidewalks, corners round junctions, and crossings with their walk signals (`Walkway`, `WalkNode`, `nearestWalkway`).
  - `nearestLane` measures how far off a lane really is, past its ends too.
- **`TrafficSim`**, the driving without entities:
  - following and bends (the intelligent driver model);
  - lights, stops and give-way by crossing-point timing, all-way stops in arrival order, and never blocking the box;
  - lane changes for turns or speed (MOBIL), a car in both lanes until across;
  - going round stuck things by the oncoming lane;
  - honking.
  - In tests, 90 cars drove a 4 × 4 grid for 5 minutes over 20 seeds with no two touching and no car waiting longer than 30 s.
- **`TrafficSystem`** runs a level's traffic:
  - It builds the network (again when the roads change) and the roads' meshes.
  - It spawns cars from `TrafficSettings3DComponent`'s prefabs round the player, out of view, keeps them in a pool, and lets them go far off.
  - The nearest cars drive as Jolt wheeled vehicles, steered after their drivers; the rest are placed along their lanes, wheels turning. They switch without a jump.
  - It notices wrecks, reads `TrafficObstacle3DComponent`s onto the lanes they stand in, and fires `TrafficHornEvent`, playing the horn.
  - Other systems report things in the road each step (`reportObstacle`); cars brake for them as for any obstacle.
  - It follows the world's floating origin.
- `TrafficQuality` (`phone`, `desktop`), `TrafficKit.systems`, `TrafficKit.ready`.
- **By hand**, saved with the scene:
  - turns banned at a junction (`Junction3DComponent.bans`), and its lights' own phases (`phases`: each its green, and the moves each road may make in it, protected lefts among them); `TrafficSignals` lets each turn go on its own, keeping a turn green across two phases that both let it go;
  - lane arrows at each end of a road (`Road3DComponent.arrowsAtStart`, `arrowsAtEnd`): a lane left only, two lanes turning together, a U-turn lane;
  - a zebra crossing at each end of a road or not (`crosswalkAtStart`, `crosswalkAtEnd`, in place of `crosswalks`).
  - Roads are named by their compass bearing from the junction (`TrafficBearing`, `TrafficRoadMoves`, `TrafficMoves`).
- **Lights**: walk lights at each end of each zebra under lights (walk, don't walk flashing as the green nears); street lamps along a road's sidewalks (`Road3DComponent.streetLights`); `TrafficSettings3DComponent.lightsOn` lights them and the cars' head and tail lights; brake lights whenever a car brakes (`CarLightsRenderProvider`).
- **`RoadDrawing`**: a road drawn through a city laid out among its roads and junctions: snapped ends, roads split where it meets or crosses them, junctions there.
- **The editor** (`package:just_traffic_kit/editor.dart`, `TrafficModule`): the Traffic designer with its Road tool and palette; the lane graph and walkways drawn over the scene; a Junction's card with its roads' arrows, bans and crossings and its phases by hand with a timeline.
