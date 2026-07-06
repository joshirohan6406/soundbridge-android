import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../../core/constants.dart';
import '../../logging/sb_logger.dart';

/// NTP-style clock synchronization with periodic re-sync and EMA smoothing.
///
/// Calculates the offset between the local clock and the host clock so that
/// audio packets can be scheduled at the correct wall-clock time.
class ClockSyncService {
  int _offsetUs = 0;
  int _rttUs = 0;
  Timer? _periodicTimer;
  String? _hostIp;
  int? _httpPort;
  bool _disposed = false;

  // Exponential moving average smoothing factor (0.0–1.0).
  static const double _emaSmoothingFactor = 0.3;
  bool _hasInitialSync = false;

  int get offsetUs => _offsetUs;
  int get rttUs => _rttUs;

  /// Perform initial synchronization — takes multiple samples and averages.
  Future<void> sync(String hostIp, int httpPort) async {
    if (_disposed) return;

    _hostIp = hostIp;
    _httpPort = httpPort;

    final offsets = <int>[];
    final rtts = <int>[];

    for (int i = 0; i < SBConstants.clockSyncSamples; i++) {
      if (_disposed) return;
      try {
        final result = await _singleSync(hostIp, httpPort);
        if (result != null) {
          offsets.add(result.offsetUs);
          rtts.add(result.rttUs);
        }
      } catch (e) {
        SBLogger.instance.warn('ClockSync', 'Sample $i failed', error: e);
      }
      if (i < SBConstants.clockSyncSamples - 1) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }

    if (_disposed) return;

    if (offsets.isNotEmpty) {
      offsets.sort();
      rtts.sort();
      _offsetUs = offsets[offsets.length ~/ 2];
      _rttUs = rtts[rtts.length ~/ 2];
      _hasInitialSync = true;
      SBLogger.instance.info(
        'ClockSync',
        'Initial sync done: offset=${_offsetUs}us, RTT=${_rttUs}us '
        '(${offsets.length} samples)',
      );
    }

    _startPeriodicSync();
  }

  void _startPeriodicSync() {
    if (_disposed) return;
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(
      Duration(seconds: SBConstants.clockSyncIntervalSeconds),
      (_) => _resync(),
    );
  }

  Future<void> _resync() async {
    if (_disposed || _hostIp == null || _httpPort == null) return;
    try {
      final result = await _singleSync(_hostIp!, _httpPort!);
      if (_disposed) return;
      if (result != null) {
        _offsetUs = _hasInitialSync
            ? (_emaSmoothingFactor * result.offsetUs +
                    (1 - _emaSmoothingFactor) * _offsetUs)
                .round()
            : result.offsetUs;
        _rttUs = (_emaSmoothingFactor * result.rttUs +
                (1 - _emaSmoothingFactor) * _rttUs)
            .round();
        SBLogger.instance.debug(
          'ClockSync',
          'Re-sync: offset=${_offsetUs}us, RTT=${_rttUs}us',
        );
      }
    } catch (e) {
      SBLogger.instance.warn('ClockSync', 'Re-sync failed', error: e);
    }
  }

  Future<_SyncResult?> _singleSync(String hostIp, int httpPort) async {
    if (_disposed) return null;
    final t1 = DateTime.now().microsecondsSinceEpoch;
    final response = await http
        .get(Uri.parse('http://$hostIp:$httpPort/time'))
        .timeout(const Duration(seconds: 3));
    final t4 = DateTime.now().microsecondsSinceEpoch;

    if (response.statusCode != 200) return null;
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final t2 = (body['receiveUs'] as num).toInt();
    final t3 = (body['transmitUs'] as num).toInt();

    final rtt = (t4 - t1) - (t3 - t2);
    final offset = ((t2 - t1) + (t3 - t4)) ~/ 2;

    return _SyncResult(offsetUs: offset, rttUs: rtt);
  }

  void dispose() {
    _disposed = true;
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }

  /// Reset for reuse (e.g. on lifecycle resume).
  void reset() {
    _disposed = false;
    _offsetUs = 0;
    _rttUs = 0;
    _hasInitialSync = false;
    _periodicTimer?.cancel();
    _periodicTimer = null;
  }
}

class _SyncResult {
  final int offsetUs;
  final int rttUs;
  const _SyncResult({required this.offsetUs, required this.rttUs});
}
