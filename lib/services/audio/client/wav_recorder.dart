import 'dart:io';
import 'dart:typed_data';
import '../../../core/constants.dart';
import '../../logging/sb_logger.dart';

/// Records decoded PCM audio to a WAV file during a listener session.
///
/// Call [start] to begin recording, [write] to append PCM frames,
/// and [stop] to finalize the WAV header and close the file.
class WavRecorder {
  RandomAccessFile? _file;
  int _dataBytes = 0;
  bool _recording = false;
  String? _filePath;
  int _sampleRate = SBConstants.sampleRate;
  int _channels = SBConstants.stereoChannels;

  bool get isRecording => _recording;
  String? get filePath => _filePath;

  /// Start recording to a new WAV file.
  Future<void> start({
    required String directory,
    required int sampleRate,
    required int channels,
    String? fileNamePrefix,
  }) async {
    await stop(); // Close any previous recording.

    _sampleRate = sampleRate;
    _channels = channels;
    _dataBytes = 0;

    final dir = Directory(directory);
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }

    final prefix = fileNamePrefix ?? 'recording';
    final ts = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    _filePath = '${dir.path}${Platform.pathSeparator}${prefix}_$ts.wav';

    try {
      _file = await File(_filePath!).open(mode: FileMode.write);
      // Write a placeholder WAV header (44 bytes). Will be patched on stop().
      await _file!.writeFrom(_buildWavHeader(0, sampleRate, channels));
      _recording = true;
      SBLogger.instance.info('WavRecorder', 'Started → $_filePath');
    } catch (e) {
      SBLogger.instance.error('WavRecorder', 'Failed to start', error: e);
      _recording = false;
      _file = null;
    }
  }

  /// Write a PCM frame (16-bit signed LE) to the recording.
  Future<void> write(Uint8List pcmData) async {
    if (!_recording || _file == null) return;
    try {
      await _file!.writeFrom(pcmData);
      _dataBytes += pcmData.length;
    } catch (e) {
      SBLogger.instance.warn('WavRecorder', 'Write failed', error: e);
    }
  }

  /// Finalize the WAV header and close the file.
  Future<String?> stop() async {
    if (!_recording || _file == null) {
      _recording = false;
      return null;
    }

    try {
      // Patch the WAV header with the actual data length.
      await _file!.setPosition(0);
      await _file!.writeFrom(_buildWavHeader(_dataBytes, _sampleRate, _channels));
      await _file!.close();
      SBLogger.instance.info(
        'WavRecorder',
        'Stopped → $_filePath (${(_dataBytes / 1024).toStringAsFixed(1)} KB)',
      );
    } catch (e) {
      SBLogger.instance.warn('WavRecorder', 'Failed to finalize', error: e);
    }

    _recording = false;
    _file = null;
    final path = _filePath;
    _filePath = null;
    return path;
  }

  Uint8List _buildWavHeader(int dataBytes, int sampleRate, int channels) {
    const bitsPerSample = 16;
    final byteRate = sampleRate * channels * bitsPerSample ~/ 8;
    final blockAlign = channels * bitsPerSample ~/ 8;

    final header = ByteData(44);
    // RIFF chunk
    header.setUint8(0, 0x52); // R
    header.setUint8(1, 0x49); // I
    header.setUint8(2, 0x46); // F
    header.setUint8(3, 0x46); // F
    header.setUint32(4, 36 + dataBytes, Endian.little); // file size - 8
    header.setUint8(8, 0x57);  // W
    header.setUint8(9, 0x41);  // A
    header.setUint8(10, 0x56); // V
    header.setUint8(11, 0x45); // E

    // fmt sub-chunk
    header.setUint8(12, 0x66); // f
    header.setUint8(13, 0x6D); // m
    header.setUint8(14, 0x74); // t
    header.setUint8(15, 0x20); // (space)
    header.setUint32(16, 16, Endian.little); // sub-chunk size
    header.setUint16(20, 1, Endian.little);  // PCM format
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);

    // data sub-chunk
    header.setUint8(36, 0x64); // d
    header.setUint8(37, 0x61); // a
    header.setUint8(38, 0x74); // t
    header.setUint8(39, 0x61); // a
    header.setUint32(40, dataBytes, Endian.little);

    return header.buffer.asUint8List();
  }
}
