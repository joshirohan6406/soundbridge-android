import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/audio_zone.dart';

/// State notifier for multi-zone audio on the listener side.
class ZoneNotifier extends StateNotifier<List<AudioZone>> {
  ZoneNotifier() : super([]);

  void setZones(List<AudioZone> zones) => state = zones;

  void updateZone(AudioZone zone) {
    state = [
      for (final z in state)
        if (z.id == zone.id) zone else z,
    ];
  }

  void addZone(AudioZone zone) {
    state = [...state, zone];
  }

  void removeZone(String zoneId) {
    state = state.where((z) => z.id != zoneId).toList();
  }

  void clearAll() => state = [];
}

final zoneProvider =
    StateNotifierProvider<ZoneNotifier, List<AudioZone>>(
  (ref) => ZoneNotifier(),
);

/// The zone this listener is currently assigned to.
final activeZoneIdProvider = StateProvider<String?>((ref) => null);
