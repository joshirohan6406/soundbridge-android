// Equalizer audio processing service.
//
// Wraps EqualizerDsp to provide a singleton-style interface compatible
// with the existing codebase. Handles initialization and preset management.
import 'dart:typed_data';
import 'equalizer_dsp.dart';

class EqualizerService {
  EqualizerDsp? _dsp;

  bool get isInitialized => _dsp != null;
  bool get enabled => _dsp?.enabled ?? false;
  set enabled(bool value) => _dsp?.enabled = value;

  List<double> get bands => _dsp?.gains ?? [0, 0, 0, 0, 0];

  /// Initialize the DSP engine for the given audio format.
  void init({required int sampleRate, required int channels}) {
    _dsp = EqualizerDsp(sampleRate: sampleRate, channels: channels);
  }

  void setBandGain(int band, double gainDb) {
    _dsp?.setBandGain(band, gainDb);
  }

  void setBands(List<double> gains) {
    _dsp?.setAllGains(gains);
  }

  void applyPreset(EqPreset preset) {
    _dsp?.applyPreset(preset);
  }

  /// Process PCM audio through the EQ. Returns the modified audio.
  Uint8List process(Uint8List pcmData) {
    return _dsp?.process(pcmData) ?? pcmData;
  }

  void reset() {
    _dsp?.reset();
    _dsp?.setAllGains([0, 0, 0, 0, 0]);
  }
}
