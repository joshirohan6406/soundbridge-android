import 'dart:collection';
import '../../../models/audio_packet.dart';
import '../../logging/sb_logger.dart';

/// Adaptive jitter buffer with packet reordering and loss detection.
///
/// Incoming packets are inserted in sequence-order. The scheduler dequeues
/// them at the correct wall-clock time. If a gap is detected, the buffer
/// signals a PLC (Packet Loss Concealment) event.
class JitterBuffer {
  final SplayTreeMap<int, AudioPacket> _buffer = SplayTreeMap();
  int _targetDepthMs;
  final int maxDepthMs;
  final int minDepthMs;
  int _lastDequeuedSeq = -1;
  int _totalReceived = 0;
  int _totalLost = 0;
  int _totalLateDropped = 0;

  JitterBuffer({
    required int targetDepthMs,
    required this.maxDepthMs,
    required this.minDepthMs,
  }) : _targetDepthMs = targetDepthMs;

  int get depth => _buffer.length;
  int get targetDepthMs => _targetDepthMs;
  int get totalReceived => _totalReceived;
  int get totalLost => _totalLost;
  int get totalLateDropped => _totalLateDropped;

  /// Packet loss ratio (0.0–1.0) over the session lifetime.
  double get lossRatio {
    final total = _totalReceived + _totalLost;
    return total > 0 ? _totalLost / total : 0.0;
  }

  /// Insert a packet, maintaining sequence order.
  void insert(AudioPacket packet) {
    _totalReceived++;

    // Drop packets that arrived too late (already played).
    if (_lastDequeuedSeq >= 0 && packet.sequenceNumber <= _lastDequeuedSeq) {
      _totalLateDropped++;
      return;
    }

    _buffer[packet.sequenceNumber] = packet;

    // Cap the buffer to prevent memory bloat.
    final maxPackets = (maxDepthMs / 20).ceil() + 5;
    while (_buffer.length > maxPackets) {
      _buffer.remove(_buffer.firstKey());
    }
  }

  /// Dequeue the next packet in sequence.
  /// Returns null if the buffer is empty or under-filled.
  AudioPacket? dequeue() {
    if (_buffer.isEmpty) return null;

    final targetPackets = (_targetDepthMs / 20).ceil();
    if (_buffer.length < targetPackets && _lastDequeuedSeq < 0) {
      // Still filling the initial buffer.
      return null;
    }

    final nextSeq = _buffer.firstKey()!;

    // Detect gaps — if we expected a sequence number and it's missing.
    if (_lastDequeuedSeq >= 0 && nextSeq > _lastDequeuedSeq + 1) {
      final gapSize = nextSeq - _lastDequeuedSeq - 1;
      _totalLost += gapSize;
      SBLogger.instance.debug(
        'JitterBuffer',
        'Gap detected: expected ${_lastDequeuedSeq + 1}, got $nextSeq ($gapSize lost)',
      );
    }

    _lastDequeuedSeq = nextSeq;
    return _buffer.remove(nextSeq);
  }

  /// Check if the next expected packet is missing (for PLC).
  bool get hasGap {
    if (_buffer.isEmpty || _lastDequeuedSeq < 0) return false;
    return _buffer.firstKey()! > _lastDequeuedSeq + 1;
  }

  /// Get the expected next sequence number.
  int get expectedNextSeq => _lastDequeuedSeq + 1;

  /// Adapt the target depth based on measured jitter.
  void adapt(int jitterMs) {
    // Target = 2x jitter, clamped to configured bounds.
    final desired = (jitterMs * 2).clamp(minDepthMs, maxDepthMs);
    // Smooth adaptation to avoid oscillation.
    _targetDepthMs = (_targetDepthMs * 0.7 + desired * 0.3).round();
  }

  /// Set target depth directly (e.g. when audio mode changes).
  void setTargetDepth(int ms) {
    _targetDepthMs = ms.clamp(minDepthMs, maxDepthMs);
  }

  void flush() {
    _buffer.clear();
    _lastDequeuedSeq = -1;
  }

  void resetStats() {
    _totalReceived = 0;
    _totalLost = 0;
    _totalLateDropped = 0;
  }
}
