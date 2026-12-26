# just_traffic_kit

City traffic for `just_game_engine` in 3-D. Roads drawn as splines become a lane graph with junctions, traffic lights, stop and give-way signs. Cars spawn round the player, follow the rules, change lanes, give way, honk, and go round what blocks them. Near the player they drive as Jolt wheeled vehicles; further off they glide along their lanes with no physics, and they switch between the two without a jump.

```dart
final engine = Engine(config: EngineConfig(
  extensions: [TrafficKit.extension], // installs the world builder kit too
  services: [Graphics3D(), Physics3D()],
));
await engine.initialize();
TrafficKit.systems(engine).forEach(engine.world.addSystem);
// Reads the cars the level will spawn with it. For a level made in code,
// await TrafficKit.ready(engine.world) once it is.
await SceneLoader.loadAsset(engine.world, 'assets/scenes/city.scene.json');
```

The app builds Jolt (`hooks: user_defines: just_jolt: build: true`).

## A city

- **Roads.** Add a `Road3DComponent` to an entity with a world builder `Spline3DComponent`: the spline is the road's centre line. Each road has lanes each way (0 one way makes it one-way), a lane width, a median, sidewalks, a kerb, a speed limit, a rank, a zebra crossing at each end or not (`crosswalkAtStart`, `crosswalkAtEnd`), and street lamps every so many metres (`streetLights`). The kit draws the road: asphalt, kerbs, sidewalks, centre, lane and edge lines, stop lines, zebra crossings and lamps. Add a `Collider3DComponent` set to **Match shape** and a static body, and the road and its sidewalks are solid. Keep a ground beneath the roads a little lower (2 cm), not level with them: wheels standing on two coplanar surfaces pick either.
- **Lane arrows.** Where each lane arriving at a road's end may go (`arrowsAtEnd`, and `arrowsAtStart` for the other way; bits of `TrafficMoves`, innermost lane first): a left-only lane, two lanes turning left together, a U-turn lane. Left empty, or 0 for a lane, the kit picks: straight on from every lane, a near turn from the outermost, a far turn from the innermost.
- **Junctions.** Put a `Junction3DComponent` where roads meet. Road ends within 5 m of it (or within its box) join it. Its box is worked out from the widest road plus its kerb corner radius (4 m), so every turn is one a car can make. Control:
  - **lights**: phases of facing roads together, or one road at a time. Each phase has green, amber and all-red times, plus an offset for green waves.
  - **stop**: lower-ranked roads stop at the line, then give way.
  - **give way**: lower-ranked roads give way.
  - **all-way stop**: first come, first served.
  - **uncontrolled**: give way to traffic from the right (from the left when keeping left), and across oncoming traffic.
  - **auto** (the default) picks from the roads: two roads make a bend, roads of different ranks get give way, four equal roads with two lanes a way get lights, and anything else gets an all-way stop.

  By hand, a junction also has **banned turns** (`bans`: no left from this road, no U-turn) and its lights' own **phases** (`phases`: in each, which roads go and where to, for how long: a protected left, then straight on, then the crossing road). Both name a road by its compass bearing from the junction (`TrafficBearing`), so they hold when roads are split, joined or renamed. A turn green in one phase and the next stays green across the change.

  The junction draws its asphalt with rounded kerbs, its corner sidewalks, its lights (lamps lit as they change) or signs, and a walk light at each end of each zebra under lights: walk while the road has red long enough to cross, don't walk flashing as its green nears.
- **Ends.** Two road ends meeting with no junction carry straight on. Any other end is a dead end, where cars turn round.
- **Walkways.** The network also has the walkways people walk (`TrafficNetwork.walkways`, `walkNodes`, `nearestWalkway`): each road's sidewalks along their middles, the corners round each junction, and a crossing over each road end with a zebra. `Walkway.walkSignal` says whether a crossing under lights shows walk for long enough to get over. `just_crowd_kit` walks people on them.
- **Traffic.** One `TrafficSettings3DComponent` per level sets:
  - which side traffic keeps to;
  - the vehicles, each a car prefab with a weight (a top entity with its model, a `Collider3DComponent`, a `RigidBody3DComponent` and a `WheeledVehicle3DComponent`, and wheel children with `VehicleWheel3DComponent`s, as a racing car's);
  - density (cars per km of lane);
  - most cars, reach and physics distance (0 for the platform's);
  - a seed;
  - a horn sound;
  - whether the street's lights are on (`lightsOn`, at night): street lamps lit, cars' head and tail lights. Brake lights show either way. A car's lamps go at the ends of its collider's box, or where its prefab's `CarLights3DComponent` puts them (a rounded nose, lamps in the wings).

## In the editor

`package:just_traffic_kit/editor.dart` gives the editor `TrafficModule`:

- **The Traffic designer** (a Level Designer kit for 3-D scenes). Its **Road tool** draws an avenue, a street, a one-way street, a country road or a highway, straight or curved, through points clicked on the ground. Points near a junction, a road's end or a road snap to it. Finished, the road joins what it was drawn to: an end at a junction joins it, an end at another road's end carries on into it (a third end there makes a junction), an end on a road's middle splits it with a junction (a T), and a road crossing another splits both with a junction where they cross. All of it is one undo step. A road cut in two keeps its settings in both pieces. The palette has the level's Traffic settings and junctions of each control. `RoadDrawing` is that layout without the editor.
- **Overlays** in every viewport: the lane graph (each lane and the way it runs, each junction's lights as they show, and a selected junction's turns coloured by where they go, its lanes' arrows and its bans), and the walkways.
- **A Junction's card**: each of its roads, by bearing, with each incoming lane's arrows (L S R U), its banned turns and its crossing, all one click each; under lights, its phases by hand (made from the running ones in one click: each phase's green, its roads' moves, their order) with a timeline of the cycle. Every change is one undo step, and the junction is built again at once. The Traffic settings' card shows the roads, lanes and junctions, and in Play the cars and what a step costs.

## How cars drive

- **Following.** Each car keeps its distance to whatever is ahead along its lane and its planned turn (the intelligent driver model), and slows for bends.
- **Junctions.** It stops at red for its turn (a left may be red while straight on is green), and at amber when it comfortably can. At signs it comes to a full stop, then waits its turn. It enters only when no car it gives way to would reach a crossing point before it is through, nobody is standing in one, and the lane beyond has room, so it never blocks the box.
- **Lane changes.** On multi-lane roads a car moves over for its turn, or to gain speed when it is safe for the car behind (MOBIL). It counts as being in both lanes until it is across.
- **Going round.** Behind something stopped for good (a wreck, a parked van: a `TrafficObstacle3DComponent` with **stays put**), it honks, then goes round by the oncoming lane once that lane is clear far enough.
- **Obstacles.** Put a `TrafficObstacle3DComponent` on the player's car, or on anything else traffic must not hit. Cars brake for it, and honk when they brake hard. Other systems can also report things in the road each step (`TrafficSystem.reportObstacle`: a key, a place, a velocity, a size); a report not repeated next step is gone. The crowd kit reports people this way.
- **Physics and rails.** The nearest cars (up to a cap) drive on physics: a pure-pursuit steer along their way, with throttle and brake following their driver. Their roll is damped (`TrafficSystem.rollDamping`), so a car rocked onto two wheels settles at once. On rails they sit at the height their springs hold them. A physics car that leaves its lane by over 3.5 m, rolls over or turns round is a wreck: it stops, becomes an obstacle, and goes once out of sight.
- **Spawning.** Cars spawn round the player (the first `StreamingSourceComponent`, else the camera) out of view, and go once far off. They are kept in a pool, not destroyed.
- **Horns.** Every honk fires `TrafficHornEvent`, and plays the horn sound there when one is set.
- **Floating origin.** When the world shifts, its roads move with it. Cars keep their place on their lanes.

`TrafficQuality.phone` (Android, iOS) allows 32 cars within 130 m, 8 of them on physics within 50 m. `desktop` allows 80 within 190 m, 18 on physics within 70 m. `TrafficSim` is the driving without entities, for tools and tests.
