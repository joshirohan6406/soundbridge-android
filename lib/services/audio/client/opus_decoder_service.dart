import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:opus_dart/opus_dart.dart';

import '../../../core/constants.dart';
import '../../logging/sb_logger.dart';

/// Opus decoder with Packet Loss Concealment (PLC) support.
///
/// When a packet is lost, calling [decodePlc] tells the Opus decoder to
/// synthesize the missing audio using its internal state — producing a
/// smooth bridge instead of silence or noise.
class OpusDecoderService {
  static bool _opusReady = false;

  SimpleOpusDecoder? _decoder;
  int? _sampleRate;
  int? _channels;

  /// Decode an Opus-encoded frame to PCM.
  Future<Uint8List> decode(
    Uint8List encodedBytes, {
    required String codec,
    required int sampleRate,
    required int channels,
  }) async {
    if (codec == SBConstants.codecPcm16) {
      return encodedBytes;
    }

    if (codec != SBConstants.codecOpus) {
      throw UnsupportedError('Unsupported audio codec: $codec');
    }

    await _ensureOpusInitialized();
    _ensureDecoder(sampleRate: sampleRate, channels: channels);
    final pcm = _decoder!.decode(input: encodedBytes);
    return pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes);
  }

  /// Invoke Opus PLC — decoder synthesizes the missing frame from its state.
  /// Returns a PCM frame that smoothly bridges the gap.
  Future<Uint8List?> decodePlc({
    required int sampleRate,
    required int channels,
  }) async {
    try {
      await _ensureOpusInitialized();
      _ensureDecoder(sampleRate: sampleRate, channels: channels);

      // Opus PLC: decode with empty input tells the decoder to generate a
      final pcm = _decoder!.decode(
        input: Uint8List(0),
      );
      return pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes);
    } catch (e) {
      SBLogger.instance.warn('OpusDecoder', 'PLC decode failed', error: e);
      return null;
    }
  }

  void dispose() {
    _decoder?.destroy();
    _decoder = null;
    _sampleRate = null;
    _channels = null;
  }

  Future<void> _ensureOpusInitialized() async {
    if (_opusReady) {
      return;
    }
    try {
      final dynamic opusLibrary = ffi.DynamicLibrary.open('libopus.so');
      initOpus(opusLibrary);
      _opusReady = true;
      SBLogger.instance.info('OpusDecoder', 'Opus library loaded');
    } catch (e) {
      SBLogger.instance.error('OpusDecoder', 'Failed to load libopus.so', error: e);
      rethrow;
    }
  }

  void _ensureDecoder({
    required int sampleRate,
    required int channels,
  }) {
    if (_decoder != null &&
        _sampleRate == sampleRate &&
        _channels == channels) {
      return;
    }

    _decoder?.destroy();
    _decoder = SimpleOpusDecoder(
      sampleRate: sampleRate,
      channels: channels,
    );
    _sampleRate = sampleRate;
    _channels = channels;
  }
}
