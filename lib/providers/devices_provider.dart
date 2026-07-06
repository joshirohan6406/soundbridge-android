import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/connected_device.dart';

class DevicesNotifier extends StateNotifier<List<ConnectedDevice>> {
  DevicesNotifier() : super([]);

  void upsertDevice(ConnectedDevice device) {
    final index = state.indexWhere((d) => d.id == device.id);
    if (index == -1) {
      state = [...state, device];
      return;
    }

    final next = [...state];
    next[index] = device;
    state = next;
  }

  void removeDevice(String deviceId) {
    state = state.where((d) => d.id != deviceId).toList();
  }

  void updateLatency(String deviceId, int latencyMs) {
    state = state.map((d) {
      if (d.id == deviceId) {
        d.addLatency(latencyMs);
        return d;
      }
      return d;
    }).toList();
  }

  void setVolume(String deviceId, double volume) {
    state = state.map((d) {
      if (d.id == deviceId) {
        d.volume = volume;
        return d;
      }
      return d;
    }).toList();
  }

  void clear() => state = [];
}

final devicesProvider =
    StateNotifierProvider<DevicesNotifier, List<ConnectedDevice>>(
  (ref) => DevicesNotifier(),
);
