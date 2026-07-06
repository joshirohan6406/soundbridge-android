import 'package:flutter/services.dart';
import '../logging/sb_logger.dart';

/// Controls the Android foreground service that keeps audio streaming alive
/// when the app is backgrounded. Uses a MethodChannel to communicate with
/// the native AudioForegroundService.
class ForegroundServiceController {
  static const MethodChannel _channel =
      MethodChannel('soundbridge/foreground_service');

  /// Start the foreground service.
  static Future<void> start({
    required String mode,
    required String hostName,
  }) async {
    try {
      await _channel.invokeMethod<void>('start', {
        'mode': mode,
        'hostName': hostName,
      });
      SBLogger.instance.info('ForegroundSvc', 'Started ($mode, $hostName)');
    } catch (e) {
      SBLogger.instance.warn('ForegroundSvc', 'Failed to start', error: e);
    }
  }

  /// Stop the foreground service.
  static Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
      SBLogger.instance.info('ForegroundSvc', 'Stopped');
    } catch (e) {
      SBLogger.instance.warn('ForegroundSvc', 'Failed to stop', error: e);
    }
  }

  /// Update the notification content (e.g. when mode changes).
  static Future<void> updateNotification({
    required String mode,
    required String hostName,
  }) async {
    try {
      await _channel.invokeMethod<void>('update', {
        'mode': mode,
        'hostName': hostName,
      });
    } catch (e) {
      SBLogger.instance.debug('ForegroundSvc', 'Update failed', error: e);
    }
  }
}
