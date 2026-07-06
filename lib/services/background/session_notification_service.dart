// Shows a persistent notification while a SoundBridge session is active.
//
// Uses flutter_local_notifications to display a foreground-style notification
// so the user knows audio is streaming in the background.
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class SessionNotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _initialized = false;

  static const String _channelId = 'soundbridge_session';
  static const String _channelName = 'Active Session';
  static const int _notificationId = 1;

  static Future<void> _ensureInitialized() async {
    if (_initialized) return;
    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidSettings);
    await _plugin.initialize(initSettings);
    _initialized = true;
  }

  /// Show the "session active" notification.
  static Future<void> showSessionActive({
    required String hostName,
    required String mode,
  }) async {
    try {
      await _ensureInitialized();
      const androidDetails = AndroidNotificationDetails(
        _channelId,
        _channelName,
        channelDescription: 'Shows when a SoundBridge session is active',
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        autoCancel: false,
        showWhen: false,
      );
      const details = NotificationDetails(android: androidDetails);
      await _plugin.show(
        _notificationId,
        'SoundBridge — $mode mode',
        'Streaming audio from $hostName',
        details,
      );
    } catch (_) {
      // Notification failure should not crash the app.
    }
  }

  /// Dismiss the session notification.
  static Future<void> dismiss() async {
    try {
      await _ensureInitialized();
      await _plugin.cancel(_notificationId);
    } catch (_) {}
  }
}
