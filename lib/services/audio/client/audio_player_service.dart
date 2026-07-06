
import 'package:flutter/services.dart';

class AudioPlayerService {
  static const MethodChannel _channel =
      MethodChannel('soundbridge/audio_playback');

  Future<void> start({
    required int sampleRate,
    required int channels,
  }) {
    return _channel.invokeMethod<void>('start', {
      'sampleRate': sampleRate,
      'channels': channels,
    });
  }

  Future<void> enqueuePcm(Uint8List data) {
    return _channel.invokeMethod<void>('writePcm', {
      'data': data,
    });
  }

  Future<void> setVolume(double volume) {
    return _channel.invokeMethod<void>('setVolume', {
      'volume': volume,
    });
  }

  Future<void> stop() {
    return _channel.invokeMethod<void>('stop');
  }
}
