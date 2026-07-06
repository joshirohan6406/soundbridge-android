import 'dart:async';
import 'dart:typed_data';
import '../../../models/audio_packet.dart';
import '../../logging/sb_logger.dart';
import '../client/jitter_buffer.dart';
import '../../network/client/clock_sync_service.dart';

/// Schedules decoded audio packets for playback at the correct wall-clock time.
///
/// Dequeues packets from the jitter buffer at a fixed interval (one frame per
/// 20ms) and dispatches them to the audio player. When a packet is missing
/// (underrun), signals PLC or injects silence.
class PacketScheduler {
  final JitterBuffer jitterBuffer;
  final ClockSyncService clockSync;
  final int sampleRate;
  final int channels;

  /// Called when a packet is ready for playback.
  void Function(AudioPacket packet)? onPacketReady;

  /// Called on underrun — receives a PLC frame or silence.
  /// If the Opus decoder supports PLC, pass null to get a concealment frame.
  void Function(Uint8List silenceOrPlc)? onUnderrun;

  /// Called when a gap is detected — allows caller to invoke Opus PLC decode.
  Future<Uint8List?> Function()? onPlcRequest;

  Timer? _timer;
  bool _running = false;
  int _underrunCount = 0;
  int _playedCount = 0;

  int get underrunCount => _underrunCount;
  int get playedCount => _playedCount;

  PacketScheduler({
    required this.jitterBuffer,
    required this.clockSync,
    required this.sampleRate,
    required this.channels,
  });

  void start() {
    _running = true;
    _underrunCount = 0;
    _playedCount = 0;
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(milliseconds: 20),
      (_) => _tick(),
    );
    SBLogger.instance.info('PacketScheduler', 'Started (${sampleRate}Hz, ${channels}ch)');
  }

  void _tick() {
    if (!_running) return;

    final packet = jitterBuffer.dequeue();
    if (packet != null) {
      _playedCount++;
      onPacketReady?.call(packet);
      return;
    }

    // Underrun — no packet available.
    _underrunCount++;

    // Try Opus PLC first (reconstructs from decoder state).
    if (onPlcRequest != null) {
      onPlcRequest!().then((plcFrame) {
        if (plcFrame != null && plcFrame.isNotEmpty) {
          onUnderrun?.call(plcFrame);
        } else {
          _injectSilence();
        }
      }).catchError((_) {
        _injectSilence();
      });
      return;
    }

    _injectSilence();
  }

  void _injectSilence() {
    // Generate a silent frame (20ms of silence).
    final frameSamples = (sampleRate * 20) ~/ 1000;
    final silenceBytes = frameSamples * channels * 2;
    onUnderrun?.call(Uint8List(silenceBytes));
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
    SBLogger.instance.info(
      'PacketScheduler',
      'Stopped — played=$_playedCount, underruns=$_underrunCount',
    );
  }
}
