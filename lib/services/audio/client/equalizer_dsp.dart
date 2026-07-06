import 'dart:math';
import 'dart:typed_data';

/// 5-band parametric equalizer using cascaded biquad IIR filters.
///
/// Each band is a second-order IIR (biquad) peaking EQ filter. Processing
/// is done in-place on 16-bit PCM audio data for zero-allocation playback.
///
/// Band center frequencies: 60Hz, 230Hz, 910Hz, 3600Hz, 14kHz
class EqualizerDsp {
  static const List<double> bandFrequencies = [60, 230, 910, 3600, 14000];
  static const List<String> bandLabels = [
    '60 Hz',
    '230 Hz',
    '910 Hz',
    '3.6 kHz',
    '14 kHz',
  ];

  final int sampleRate;
  final int channels;
  final List<double> _gains; // dB per band, -12 to +12
  late final List<_BiquadFilter> _filters;
  bool _enabled = true;

  EqualizerDsp({
    required this.sampleRate,
    required this.channels,
    List<double>? initialGains,
  }) : _gains = initialGains ?? List.filled(5, 0.0) {
    _filters = List.generate(5, (i) => _BiquadFilter());
    _recomputeCoefficients();
  }

  bool get enabled => _enabled;
  set enabled(bool value) => _enabled = value;

  List<double> get gains => List.unmodifiable(_gains);

  /// Set the gain (in dB) for a specific band (0–4).
  void setBandGain(int band, double gainDb) {
    if (band < 0 || band >= 5) return;
    _gains[band] = gainDb.clamp(-12.0, 12.0);
    _recomputeCoefficients();
  }

  /// Set all 5 band gains at once.
  void setAllGains(List<double> gains) {
    for (int i = 0; i < 5 && i < gains.length; i++) {
      _gains[i] = gains[i].clamp(-12.0, 12.0);
    }
    _recomputeCoefficients();
  }

  /// Apply a named preset.
  void applyPreset(EqPreset preset) {
    setAllGains(preset.gains);
  }

  /// Process PCM audio in-place. [data] must be 16-bit signed LE PCM.
  Uint8List process(Uint8List data) {
    if (!_enabled || _gains.every((g) => g.abs() < 0.1)) {
      return data; // All flat → passthrough
    }

    final samples = Int16List.view(
      data.buffer,
      data.offsetInBytes,
      data.lengthInBytes ~/ 2,
    );

    // Process each sample through all 5 biquad filters in cascade.
    for (int i = 0; i < samples.length; i++) {
      double sample = samples[i].toDouble();
      for (int band = 0; band < 5; band++) {
        sample = _filters[band].processSample(sample, i % channels);
      }
      samples[i] = sample.round().clamp(-32768, 32767);
    }

    return data;
  }

  void reset() {
    for (final f in _filters) {
      f.reset();
    }
  }

  void _recomputeCoefficients() {
    for (int i = 0; i < 5; i++) {
      _filters[i].setPeakingEq(
        sampleRate: sampleRate.toDouble(),
        frequency: bandFrequencies[i],
        gainDb: _gains[i],
        q: 1.4, // Moderate Q for musical EQ
      );
    }
  }
}

/// Second-order IIR biquad filter with per-channel state.
class _BiquadFilter {
  // Coefficients
  double _b0 = 1, _b1 = 0, _b2 = 0;
  double _a1 = 0, _a2 = 0;

  // Per-channel delay line (supports up to stereo)
  final List<double> _x1 = [0, 0], _x2 = [0, 0];
  final List<double> _y1 = [0, 0], _y2 = [0, 0];

  /// Configure as a peaking EQ filter using the Audio EQ Cookbook formulas.
  void setPeakingEq({
    required double sampleRate,
    required double frequency,
    required double gainDb,
    required double q,
  }) {
    final a = pow(10, gainDb / 40.0);
    final w0 = 2.0 * pi * frequency / sampleRate;
    final cosW0 = cos(w0);
    final sinW0 = sin(w0);
    final alpha = sinW0 / (2.0 * q);

    final b0 = 1.0 + alpha * a;
    final b1 = -2.0 * cosW0;
    final b2 = 1.0 - alpha * a;
    final a0 = 1.0 + alpha / a;
    final a1 = -2.0 * cosW0;
    final a2 = 1.0 - alpha / a;

    // Normalize by a0.
    _b0 = b0 / a0;
    _b1 = b1 / a0;
    _b2 = b2 / a0;
    _a1 = a1 / a0;
    _a2 = a2 / a0;
  }

  double processSample(double x, int channel) {
    final ch = channel.clamp(0, 1);
    final y = _b0 * x + _b1 * _x1[ch] + _b2 * _x2[ch] -
        _a1 * _y1[ch] - _a2 * _y2[ch];

    _x2[ch] = _x1[ch];
    _x1[ch] = x;
    _y2[ch] = _y1[ch];
    _y1[ch] = y;

    return y;
  }

  void reset() {
    _x1[0] = _x1[1] = 0;
    _x2[0] = _x2[1] = 0;
    _y1[0] = _y1[1] = 0;
    _y2[0] = _y2[1] = 0;
  }
}

/// EQ presets with hand-tuned gain curves.
class EqPreset {
  final String name;
  final String icon;
  final List<double> gains;

  const EqPreset({required this.name, required this.icon, required this.gains});

  static const flat = EqPreset(
    name: 'Flat',
    icon: '🎚️',
    gains: [0, 0, 0, 0, 0],
  );

  static const bassBoost = EqPreset(
    name: 'Bass Boost',
    icon: '🔊',
    gains: [8, 5, 0, 0, 0],
  );

  static const vocal = EqPreset(
    name: 'Vocal',
    icon: '🎤',
    gains: [-2, 0, 4, 3, -1],
  );

  static const treble = EqPreset(
    name: 'Treble',
    icon: '✨',
    gains: [0, 0, 0, 4, 7],
  );

  static const concert = EqPreset(
    name: 'Concert',
    icon: '🎵',
    gains: [5, 2, 0, 2, 4],
  );

  static const lateNight = EqPreset(
    name: 'Late Night',
    icon: '🌙',
    gains: [3, 1, -1, 1, 3],
  );

  static const allPresets = [flat, bassBoost, vocal, treble, concert, lateNight];
}
