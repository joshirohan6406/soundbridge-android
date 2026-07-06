import 'package:flutter/services.dart';

import '../../../core/constants.dart';
import '../../../models/audio_mode.dart';
import '../../../models/host_audio_source.dart';

class UdpStreamer {
  static const MethodChannel _channel = MethodChannel('soundbridge/audio_host');

  Future<bool> isSystemAudioSupported() async {
    return (await _channel.invokeMethod<bool>('isSystemAudioSupported')) ??
        false;
  }

  Future<bool> requestSystemAudioPermission() async {
    return (await _channel
            .invokeMethod<bool>('requestSystemAudioPermission')) ??
        false;
  }

  Future<void> start({
    int sampleRate = SBConstants.sampleRate,
    int channels = SBConstants.monoChannels,
    AudioMode mode = AudioMode.music,
    HostAudioSource source = HostAudioSource.microphone,
  }) {
    return _channel.invokeMethod<void>(
      'startHostAudio',
      {
        'sampleRate': sampleRate,
        'channels': channels,
        'modeIndex': mode.index,
        'source': source.wireName,
      },
    );
  }

  Future<void> addClient({
    required String deviceId,
    required String ip,
    int port = SBConstants.audioPort,
  }) {
    return _channel.invokeMethod<void>(
      'addClient',
      {
        'deviceId': deviceId,
        'ip': ip,
        'port': port,
      },
    );
  }

  Future<void> removeClient(String deviceId) {
    return _channel.invokeMethod<void>(
      'removeClient',
      {'deviceId': deviceId},
    );
  }

  Future<void> setMode(AudioMode mode) {
    return _channel.invokeMethod<void>(
      'setMode',
      {'modeIndex': mode.index},
    );
  }

  Future<void> clearClients() {
    return _channel.invokeMethod<void>('clearClients');
  }

  Future<bool> isRunning() async {
    return (await _channel.invokeMethod<bool>('isHostAudioRunning')) ?? false;
  }

  Future<void> stop() {
    return _channel.invokeMethod<void>('stopHostAudio');
  }
}
