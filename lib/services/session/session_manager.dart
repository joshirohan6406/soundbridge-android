import 'dart:io';
import 'package:uuid/uuid.dart';
import '../../models/session.dart';
import '../../models/connected_device.dart';
import '../../models/audio_mode.dart';
import '../../models/join_method.dart';
import '../../models/connection_status.dart';
import '../../core/constants.dart';
import 'session_password_service.dart';

class SessionManager {
  Session? _session;
  final Map<String, ConnectedDevice> _devices = {};
  String? _passwordHash;

  void Function(ConnectedDevice device)? onDeviceJoined;
  void Function(ConnectedDevice device)? onDeviceUpdated;
  void Function(String deviceId, String reason)? onDeviceLeft;
  void Function()? onSessionEnded;

  Session? get currentSession => _session;
  List<ConnectedDevice> get devices => _devices.values.toList();
  int get deviceCount => _devices.length;
  int get connectedDeviceCount => _devices.values
      .where((device) => device.status == ConnectionStatus.connected)
      .length;
  bool get hasSession => _session != null;
  ConnectedDevice? deviceById(String deviceId) => _devices[deviceId];

  Future<Session> createSession({
    required String ip,
    AudioMode mode = AudioMode.music,
    String? hostNameOverride,
    String? password,
  }) async {
    final id = const Uuid().v4();
    String hostName;
    if (hostNameOverride != null && hostNameOverride.trim().isNotEmpty) {
      hostName = hostNameOverride.trim();
    } else {
      try {
        hostName = Platform.localHostname;
      } catch (_) {
        hostName = 'SoundBridge Host';
      }
    }
    _passwordHash = (password != null && password.isNotEmpty)
        ? SessionPasswordService.hash(password)
        : null;
    _session = Session(
      id: id,
      hostName: hostName,
      ip: ip,
      audioPort: SBConstants.audioPort,
      controlPort: SBConstants.controlPort,
      httpPort: SBConstants.httpPort,
      mode: mode,
      hasPassword: password != null && password.isNotEmpty,
      startedAt: DateTime.now(),
    );
    _devices.clear();
    return _session!;
  }

  String? validateJoin({
    required String deviceId,
    String? passwordHash,
    int maxDevices = 10,
  }) {
    if (_session == null) return 'no_session';
    final existingDevice = _devices.containsKey(deviceId);
    if (!existingDevice && _devices.length >= maxDevices) return 'session_full';
    if (_passwordHash != null && passwordHash != _passwordHash) {
      return 'wrong_password';
    }
    return null;
  }

  ConnectedDevice registerDevice({
    required String deviceId,
    required String displayName,
    required String ip,
    required JoinMethod joinMethod,
    ConnectionStatus status = ConnectionStatus.connected,
  }) {
    final existed = _devices.containsKey(deviceId);
    final device = ConnectedDevice(
      id: deviceId,
      displayName: displayName,
      ip: ip,
      joinMethod: joinMethod,
      joinedAt: DateTime.now(),
      status: status,
    );
    _devices[deviceId] = device;
    if (existed) {
      onDeviceUpdated?.call(device);
    } else {
      onDeviceJoined?.call(device);
    }
    return device;
  }

  void removeDevice(String deviceId, {String reason = 'voluntary'}) {
    if (_devices.containsKey(deviceId)) {
      _devices.remove(deviceId);
      onDeviceLeft?.call(deviceId, reason);
    }
  }

  void updateLatency(String deviceId, int latencyMs) {
    final device = _devices[deviceId];
    if (device == null) return;
    device.addLatency(latencyMs);
    onDeviceUpdated?.call(device);
  }

  void setVolume(String deviceId, double volume) {
    final device = _devices[deviceId];
    if (device == null) return;
    device.volume = volume;
    onDeviceUpdated?.call(device);
  }

  void setDeviceStatus(String deviceId, ConnectionStatus status) {
    final device = _devices[deviceId];
    if (device == null || device.status == status) return;
    device.status = status;
    onDeviceUpdated?.call(device);
  }

  void setMode(AudioMode mode) {
    if (_session != null) {
      _session = _session!.copyWith(mode: mode);
    }
  }

  void endSession() {
    _devices.clear();
    _session = null;
    _passwordHash = null;
    onSessionEnded?.call();
  }

  bool verifyPassword(String hash) =>
      _passwordHash == null || _passwordHash == hash;
}
