import 'dart:async';
import '../../../core/constants.dart';
import '../../logging/sb_logger.dart';

/// Monitors network quality (latency, jitter, packet loss) and reports
/// statistics to the host for adaptive bitrate decisions.
class NetworkMonitor {
  final List<int> _latencies = [];
  final List<int> _jitters = [];
  int _lastLatencyMs = 0;
  int _lastJitterMs = 0;
  int _packetsReceived = 0;
  int _packetsLost = 0;
  int _lastSequence = -1;
  Timer? _reportTimer;

  void Function(int latencyMs, int jitterMs)? onStats;

  int get latencyMs => _lastLatencyMs;
  int get jitterMs => _lastJitterMs;
  int get packetsReceived => _packetsReceived;
  int get packetsLost => _packetsLost;

  /// Packet loss ratio (0.0–1.0).
  double get lossRatio {
    final total = _packetsReceived + _packetsLost;
    return total > 0 ? _packetsLost / total : 0.0;
  }

  /// Record a received packet and calculate latency/jitter.
  void recordPacket(int sentTimestampUs, int receivedAtHostUs) {
    _packetsReceived++;
    final oneWayUs = (receivedAtHostUs - sentTimestampUs).abs();
    final oneWayMs = oneWayUs ~/ 1000;

    _latencies.add(oneWayMs);
    if (_latencies.length > 50) _latencies.removeAt(0);

    _lastLatencyMs = oneWayMs;

    if (_latencies.length >= 2) {
      final prev = _latencies[_latencies.length - 2];
      final jitter = (oneWayMs - prev).abs();
      _jitters.add(jitter);
      if (_jitters.length > 50) _jitters.removeAt(0);
      _lastJitterMs = _jitters.isEmpty
          ? 0
          : (_jitters.reduce((a, b) => a + b) / _jitters.length).round();
    }

    onStats?.call(_lastLatencyMs, _lastJitterMs);
  }

  /// Track sequence numbers for packet loss detection.
  void recordSequence(int seq) {
    if (_lastSequence >= 0 && seq > _lastSequence + 1) {
      _packetsLost += seq - _lastSequence - 1;
    }
    _lastSequence = seq;
  }

  /// Start periodic stats reporting to the host via WebSocket.
  void startReporting(
    void Function(Map<String, dynamic>) send,
    String deviceId,
  ) {
    _reportTimer?.cancel();
    _reportTimer = Timer.periodic(
      Duration(seconds: SBConstants.pingIntervalSeconds * 2),
      (_) {
        send({
          'type': SBConstants.msgLatencyReport,
          'deviceId': deviceId,
          'latencyMs': _lastLatencyMs,
          'jitterMs': _lastJitterMs,
          'lossRatio': lossRatio,
          'packetsReceived': _packetsReceived,
          'packetsLost': _packetsLost,
        });
      },
    );
    SBLogger.instance.info('NetworkMonitor', 'Reporting started');
  }

  void stopReporting() {
    _reportTimer?.cancel();
    _reportTimer = null;
  }

  /// Get average latency over recent samples.
  int get avgLatencyMs {
    if (_latencies.isEmpty) return 0;
    return (_latencies.reduce((a, b) => a + b) / _latencies.length).round();
  }

  void reset() {
    _latencies.clear();
    _jitters.clear();
    _lastLatencyMs = 0;
    _lastJitterMs = 0;
    _packetsReceived = 0;
    _packetsLost = 0;
    _lastSequence = -1;
    stopReporting();
  }
}
