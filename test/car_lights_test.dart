// A car prefab's own lamps (CarLights3DComponent): saved and read back, a
// prefab without its fields reads the defaults, and the store manifest
// names it.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine/just_game_engine.dart';
import 'package:just_traffic_kit/just_traffic_kit.dart';

void main() {
  test('its lamps are saved and read back', () {
    final lights = CarLights3DComponent(
      headlight: Vector3(0.58, -0.76, -1.62),
      taillight: Vector3(0.62, -0.82, 1.9),
      headlightSize: Vector2(0.2, 0.2),
      taillightSize: Vector2(0.1, 0.16),
    );
    final json = jsonDecode(jsonEncode(TrafficKit.carLights.encode(lights))) as Map<String, dynamic>;
    expect(json['type'], 'CarLights3DComponent');
    final back = TrafficKit.carLights.decode(json);
    expect(back.headlight, Vector3(0.58, -0.76, -1.62));
    expect(back.taillight, Vector3(0.62, -0.82, 1.9));
    expect(back.headlightSize, Vector2(0.2, 0.2));
    expect(back.taillightSize, Vector2(0.1, 0.16));
    // Read back as copies: editing one leaves the other.
    back.headlight.x = 9;
    expect(lights.headlight.x, 0.58);
  });

  test('a prefab without its fields reads the defaults', () {
    final back = TrafficKit.carLights.decode({'type': 'CarLights3DComponent', 'fields': <String, dynamic>{}});
    final fresh = CarLights3DComponent();
    expect(back.headlight, fresh.headlight);
    expect(back.taillight, fresh.taillight);
    expect(back.headlightSize, fresh.headlightSize);
    expect(back.taillightSize, fresh.taillightSize);
  });

  test('the store manifest names every component the kit saves', () {
    final manifest = jsonDecode(File('just_store.json').readAsStringSync()) as Map<String, dynamic>;
    final listed = ((manifest['runtime'] as Map)['componentTypes'] as List).cast<String>();
    for (final d in TrafficKit.definitions) {
      expect(listed, contains(d.type));
    }
  });
}
