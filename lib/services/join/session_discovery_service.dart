import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../../core/constants.dart';
import '../../models/audio_mode.dart';
import '../../models/session.dart';
import '../logging/sb_logger.dart';

/// Discovers SoundBridge hosts on the local network via UDP broadcast.
///
/// Hosts send a JSON beacon on port 5558 every 3 seconds. This service
/// listens for those beacons and emits discovered sessions.
class SessionDiscoveryService {
  void Function(Session session)? onSessionFound;

  RawDatagramSocket? _socket;
  bool _running = false;
  final Map<String, Session> _discovered = {};

  bool get isRunning => _running;
  List<Session> get discoveredSessions => List.unmodifiable(_discovered.values);

  /// Start listening for SoundBridge host broadcasts.
  Future<void> start() async {
    if (_running) return;
    _running = true;

    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        5558,
        reuseAddress: true,
        reusePort: true,
      );

      _socket!.broadcastEnabled = true;
      _socket!.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _socket!.receive();
          if (dg != null) {
            _handleBroadcast(dg);
          }
        }
      });

      SBLogger.instance.info('Discovery', 'Started listening on port 5558');
    } catch (e) {
      SBLogger.instance.warn('Discovery', 'Failed to start', error: e);
      _running = false;
    }
  }

  void _handleBroadcast(Datagram dg) {
    try {
      final data = jsonDecode(String.fromCharCodes(dg.data)) as Map<String, dynamic>;
      final app = data['app'] as String? ?? '';
      if (app != SBConstants.appId) return;

      final sessionId = data['sessionId'] as String? ?? '';
      final hostName = data['hostName'] as String? ?? 'Unknown Host';
      final ip = dg.address.address;
      final audioPort = (data['audioPort'] as num?)?.toInt() ?? SBConstants.audioPort;
      final controlPort = (data['controlPort'] as num?)?.toInt() ?? SBConstants.controlPort;
      final httpPort = (data['httpPort'] as num?)?.toInt() ?? SBConstants.httpPort;

      final session = Session(
        id: sessionId,
        hostName: hostName,
        ip: ip,
        audioPort: audioPort,
        controlPort: controlPort,
        httpPort: httpPort,
        mode: AudioMode.music,
        hasPassword: false,
        startedAt: DateTime.now(),
      );

      if (!_discovered.containsKey(sessionId)) {
        SBLogger.instance.info('Discovery', 'Found host: $hostName ($ip)');
      }

      _discovered[sessionId] = session;
      onSessionFound?.call(session);
    } catch (e) {
      SBLogger.instance.debug('Discovery', 'Invalid broadcast', error: e);
    }
  }

  /// Stop listening for host broadcasts.
  Future<void> stop() async {
    _running = false;
    _socket?.close();
    _socket = null;
    _discovered.clear();
    SBLogger.instance.info('Discovery', 'Stopped');
  }
}
