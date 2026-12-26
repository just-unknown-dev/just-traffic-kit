// A level's cars are read with it: the settings say which prefabs the
// traffic will spawn.

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

void main() {
  test('the level needs the vehicles its traffic can spawn', () {
    final context = EngineContext(extensions: [TrafficKit.extension]);
    addTearDown(context.dispose);
    final settings = TrafficSettings3DComponent(
      vehicles: const [TrafficVehicleChoice('a.prefab.json'), TrafficVehicleChoice('b.prefab.json', weight: 0.2), TrafficVehicleChoice('never.prefab.json', weight: 0)],
    );
    expect(context.sceneNeeds.of([settings]).prefabs, {'a.prefab.json', 'b.prefab.json'});
    settings.enabled = false;
    expect(context.sceneNeeds.of([settings]).isEmpty, isTrue);
  });
}
