import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/constants.dart';
import '../../core/theme.dart';
import '../../models/audio_mode.dart';
import '../../models/connected_device.dart';
import '../../models/connection_status.dart';
import '../../models/host_audio_source.dart';
import '../../models/session.dart';
import '../../providers/app_mode_provider.dart';
import '../../providers/devices_provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/join/join_service.dart';
import '../../services/join/nfc_service.dart';
import '../../services/join/qr_service.dart';
import '../../services/network/host/http_handshake_server.dart';
import '../../services/network/host/udp_streamer.dart';
import '../../services/network/host/websocket_server.dart';
import '../../services/session/session_manager.dart';

class HostScreen extends ConsumerStatefulWidget {
  const HostScreen({super.key});

  @override
  ConsumerState<HostScreen> createState() => _HostScreenState();
}

class _HostScreenState extends ConsumerState<HostScreen>
    with WidgetsBindingObserver {
  static const int _sampleRate = SBConstants.sampleRate;

  final SessionManager _sessionManager = SessionManager();
  late final HttpHandshakeServer _httpServer;
  late final WebSocketServer _webSocketServer;
  final UdpStreamer _udpStreamer = UdpStreamer();
  final Set<String> _activeUdpClients = <String>{};

  bool _busy = false;
  bool _nfcBusy = false;
  bool _hostStreamSuspendedForLifecycle = false;
  bool _hostStreamRestarting = false;
  String? _error;
  String? _nfcStatus;
  HostAudioSource _activeHostAudioSource = HostAudioSource.microphone;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _httpServer = HttpHandshakeServer(
      sessionManager: _sessionManager,
      sampleRate: _sampleRate,
      channels: SBConstants.monoChannels,
    );
    _webSocketServer = WebSocketServer(sessionManager: _sessionManager);
    _bindSessionCallbacks();
  }

  void _bindSessionCallbacks() {
    _sessionManager.onDeviceJoined = (device) {
      unawaited(_syncDevice(device));
    };
    _sessionManager.onDeviceUpdated = (device) {
      unawaited(_syncDevice(device));
    };
    _sessionManager.onDeviceLeft = (deviceId, _) {
      ref.read(devicesProvider.notifier).removeDevice(deviceId);
      _activeUdpClients.remove(deviceId);
      unawaited(_udpStreamer.removeClient(deviceId));
      if (mounted) {
        setState(() {});
      }
    };
    _sessionManager.onSessionEnded = () {
      ref.read(devicesProvider.notifier).clear();
      ref.read(sessionProvider.notifier).clearSession();
      ref.read(appModeProvider.notifier).setIdle();
      if (mounted) {
        setState(() {});
      }
    };
  }

  Future<void> _syncDevice(ConnectedDevice device) async {
    ref.read(devicesProvider.notifier).upsertDevice(device);
    if (device.status == ConnectionStatus.connected) {
      if (_activeUdpClients.add(device.id)) {
        await _udpStreamer.addClient(deviceId: device.id, ip: device.ip);
      }
    } else {
      if (_activeUdpClients.remove(device.id)) {
        await _udpStreamer.removeClient(device.id);
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _startHosting(SettingsState settings) async {
    if (_busy || _sessionManager.hasSession) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final activeSource = await _resolveHostAudioSource(
        settings.hostAudioSource,
      );
      final channels = activeSource == HostAudioSource.system
          ? SBConstants.stereoChannels
          : SBConstants.monoChannels;

      final ip = await _resolveLocalIp();
      final session = await _sessionManager.createSession(
        ip: ip,
        mode: settings.defaultMode,
        hostNameOverride: settings.displayName,
      );

      ref.read(devicesProvider.notifier).clear();
      ref.read(sessionProvider.notifier).setSession(session);
      ref.read(appModeProvider.notifier).setHosting();
      _activeHostAudioSource = activeSource;
      _httpServer.configureAudio(
        sampleRate: _sampleRate,
        channels: channels,
        codec: SBConstants.codecOpus,
      );
      _webSocketServer.configureAudio(
        sampleRate: _sampleRate,
        channels: channels,
        codec: SBConstants.codecOpus,
      );

      await _httpServer.start();
      await _webSocketServer.start();
      await _udpStreamer.start(
        sampleRate: _sampleRate,
        channels: channels,
        mode: settings.defaultMode,
        source: activeSource,
      );
      await _restoreUdpClients();
      _hostStreamSuspendedForLifecycle = false;

      if (mounted) {
        setState(() {});
      }
    } catch (error) {
      await _stopHosting(notifyClients: false);
      _error = _friendlyStartError(error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<HostAudioSource> _resolveHostAudioSource(
    HostAudioSource preferredSource, {
    bool allowFallback = true,
  }) async {
    if (preferredSource == HostAudioSource.system) {
      final supported = await _udpStreamer.isSystemAudioSupported();
      if (supported) {
        final granted = await _udpStreamer.requestSystemAudioPermission();
        if (granted) {
          if (mounted) {
            setState(() {
              _nfcStatus = 'System audio capture is ready for hosting.';
            });
          }
          return HostAudioSource.system;
        }
        if (!allowFallback) {
          throw Exception('system_audio_permission_required');
        }
        if (mounted) {
          setState(() {
            _nfcStatus =
                'System audio capture was cancelled, so hosting will use the microphone instead.';
          });
        }
      } else {
        if (!allowFallback) {
          throw Exception(
            'System audio capture is not supported on this device.',
          );
        }
        if (mounted) {
          setState(() {
            _nfcStatus =
                'System audio capture is not supported on this device, so hosting will use the microphone.';
          });
        }
      }
    }

    final permission = await Permission.microphone.request();
    if (!permission.isGranted) {
      throw Exception(
          'Microphone permission is required for fallback host audio.');
    }
    return HostAudioSource.microphone;
  }

  String _friendlyStartError(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '');
    if (message.contains('system_audio_permission_required')) {
      return 'Allow system audio capture to host phone audio, or switch the host source to Microphone in Settings.';
    }
    if (message.contains('host_start_failed')) {
      return 'Hosting could not start. Try reopening SoundBridge and making sure no other capture app is running.';
    }
    return message;
  }

  Future<void> _stopHosting({bool notifyClients = true}) async {
    _activeUdpClients.clear();
    _hostStreamSuspendedForLifecycle = false;
    try { await _udpStreamer.stop(); } catch (_) {}
    try { await _udpStreamer.clearClients(); } catch (_) {}
    try { await _webSocketServer.stop(notifyClients: notifyClients); } catch (_) {}
    try { await _httpServer.stop(); } catch (_) {}
    _sessionManager.endSession();
  }

  Future<void> _restoreUdpClients() async {
    await _udpStreamer.clearClients();
    for (final device in _sessionManager.devices) {
      if (device.status != ConnectionStatus.connected) {
        continue;
      }
      _activeUdpClients.add(device.id);
      await _udpStreamer.addClient(deviceId: device.id, ip: device.ip);
    }
  }

  Future<void> _suspendHostStreamingForLifecycle() async {
    if (_busy ||
        !_sessionManager.hasSession ||
        _hostStreamSuspendedForLifecycle ||
        _hostStreamRestarting) {
      return;
    }

    _hostStreamSuspendedForLifecycle = true;
    if (mounted) {
      setState(() {
        _nfcStatus =
            'Host audio will recover automatically when you return to the app.';
      });
    }
  }

  Future<void> _resumeHostStreamingForLifecycle(SettingsState settings) async {
    if (_busy ||
        !_sessionManager.hasSession ||
        !_hostStreamSuspendedForLifecycle ||
        _hostStreamRestarting) {
      return;
    }

    _hostStreamRestarting = true;
    if (mounted) {
      setState(() {
        _error = null;
      });
    }

    try {
      final stillRunning = await _udpStreamer.isRunning();
      if (stillRunning) {
        _hostStreamSuspendedForLifecycle = false;
        if (mounted) {
          setState(() {
            _nfcStatus = 'Host audio stayed active while the app was backgrounded.';
          });
        }
        return;
      }

      final activeSource = await _resolveHostAudioSource(
        _activeHostAudioSource,
        allowFallback: false,
      );
      final channels = activeSource == HostAudioSource.system
          ? SBConstants.stereoChannels
          : SBConstants.monoChannels;
      _activeHostAudioSource = activeSource;
      _httpServer.configureAudio(
        sampleRate: _sampleRate,
        channels: channels,
        codec: SBConstants.codecOpus,
      );
      _webSocketServer.configureAudio(
        sampleRate: _sampleRate,
        channels: channels,
        codec: SBConstants.codecOpus,
      );
      await _udpStreamer.start(
        sampleRate: _sampleRate,
        channels: channels,
        mode: settings.defaultMode,
        source: activeSource,
      );
      await _restoreUdpClients();
      _hostStreamSuspendedForLifecycle = false;
      if (mounted) {
        setState(() {
          _nfcStatus = 'Host audio resumed after returning to the app.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _friendlyStartError(error);
        });
      }
    } finally {
      _hostStreamRestarting = false;
      if (mounted) {
        setState(() {});
      }
    }
  }

  Future<void> _handleStopHosting() async {
    if (_busy || !_sessionManager.hasSession) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await _stopHosting();
    } catch (error) {
      _error = error.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _setMode(AudioMode mode) async {
    await ref.read(settingsProvider.notifier).setDefaultMode(mode);
    if (!_sessionManager.hasSession) {
      return;
    }

    _sessionManager.setMode(mode);
    final updatedSession = _sessionManager.currentSession;
    if (updatedSession != null) {
      ref.read(sessionProvider.notifier).setSession(updatedSession);
    }
    await _udpStreamer.setMode(mode);
    _webSocketServer.broadcast({
      'type': SBConstants.msgModeChange,
      'mode': mode.name,
    });
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _resyncListeners({String? deviceId}) async {
    if (!_sessionManager.hasSession) {
      return;
    }

    final payload = {'type': SBConstants.msgResync};
    if (deviceId == null) {
      _webSocketServer.broadcast(payload);
    } else {
      _webSocketServer.sendTo(deviceId, payload);
    }

    if (mounted) {
      setState(() {
        _nfcStatus = deviceId == null
            ? 'Asked all listeners to resync playback.'
            : 'Asked listener to resync playback.';
      });
    }
  }

  Future<void> _setDeviceVolume(ConnectedDevice device, double volume) async {
    final normalized = (volume.clamp(0.0, 2.0)).toDouble();
    _sessionManager.setVolume(device.id, normalized);
    _webSocketServer.sendTo(
      device.id,
      {
        'type': SBConstants.msgSetVolume,
        'volume': normalized,
      },
    );

    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _shareSessionViaNfc(Session session) async {
    if (_nfcBusy) {
      return;
    }

    final nfcAvailable = await NfcService.isAvailable;
    if (!nfcAvailable) {
      if (mounted) {
        setState(() {
          _nfcStatus = 'NFC is not available on this device.';
        });
      }
      return;
    }

    if (mounted) {
      setState(() {
        _nfcBusy = true;
        _nfcStatus = 'Hold another phone near this host to share the session.';
      });
    }
    ref.read(sessionProvider.notifier).updateNfcStatus(true);

    final didWrite = await NfcService.writeSessionPayload(session);

    ref.read(sessionProvider.notifier).updateNfcStatus(false);
    if (mounted) {
      setState(() {
        _nfcBusy = false;
        _nfcStatus = didWrite
            ? 'Session shared over NFC.'
            : 'NFC share was cancelled or failed.';
      });
    }
  }

  Future<String> _resolveLocalIp() async {
    final wifiIp = await NetworkInfo().getWifiIP();
    if (wifiIp != null && wifiIp.isNotEmpty) {
      return wifiIp;
    }

    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (!address.isLoopback) {
          return address.address;
        }
      }
    }

    throw Exception('Could not find a Wi-Fi IP for hosting.');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!_sessionManager.hasSession) {
      return;
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      unawaited(_suspendHostStreamingForLifecycle());
      return;
    }

    if (state == AppLifecycleState.resumed) {
      final settings = ref.read(settingsProvider);
      unawaited(_resumeHostStreamingForLifecycle(settings));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sessionManager.onDeviceJoined = null;
    _sessionManager.onDeviceUpdated = null;
    _sessionManager.onDeviceLeft = null;
    _sessionManager.onSessionEnded = null;
    _activeUdpClients.clear();
    // Schedule async cleanup — can't await in dispose().
    scheduleMicrotask(() async {
      try { await _udpStreamer.stop(); } catch (_) {}
      try { await _udpStreamer.clearClients(); } catch (_) {}
      try { await _webSocketServer.stop(); } catch (_) {}
      try { await _httpServer.stop(); } catch (_) {}
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final session = ref.watch(sessionProvider);
    final devices = ref.watch(devicesProvider);
    final connectedCount = devices
        .where((device) => device.status == ConnectionStatus.connected)
        .length;
    final pendingCount = devices
        .where((device) => device.status == ConnectionStatus.connecting)
        .length;

    return Scaffold(
      backgroundColor: SBColors.bg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: [
            _header(context),
            const SizedBox(height: 18),
            _heroCard(
              hosting: session != null,
              connectedCount: connectedCount,
              pendingCount: pendingCount,
              settings: settings,
              activeSource: _activeHostAudioSource,
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              _errorCard(_error!),
            ],
            if (_nfcStatus != null) ...[
              const SizedBox(height: 12),
              _infoCard(_nfcStatus!),
            ],
            const SizedBox(height: 18),
            _modeCard(settings.defaultMode),
            const SizedBox(height: 18),
            if (session != null) ...[
              _joinCard(session),
              const SizedBox(height: 18),
              _hostToolsCard(session, settings),
              const SizedBox(height: 18),
              _devicesCard(devices),
            ] else
              _emptyDevicesCard(),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    return Row(
      children: [
        GestureDetector(
          onTap: () => context.pop(),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: SBColors.surface2,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: SBColors.border1),
            ),
            child: const Icon(
              Icons.arrow_back_rounded,
              color: SBColors.textPrimary,
              size: 18,
            ),
          ),
        ),
        const SizedBox(width: 14),
        Text(
          'Host Session',
          style: TextStyle(
            fontFamily: SBFonts.syne,
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: SBColors.textPrimary,
          ),
        ),
      ],
    );
  }

  Widget _heroCard({
    required bool hosting,
    required int connectedCount,
    required int pendingCount,
    required SettingsState settings,
    required HostAudioSource activeSource,
  }) {
    final buttonLabel = hosting
        ? (_busy ? 'Stopping...' : 'Stop hosting')
        : (_busy ? 'Starting...' : 'Start hosting');
    final source = hosting ? activeSource : settings.hostAudioSource;
    final sourceLabel = source == HostAudioSource.system
        ? 'System audio live'
        : 'Microphone live';
    final sourceDescription = source == HostAudioSource.system
        ? 'This host streams the phone audio output to listeners over local Wi-Fi.'
        : 'This host currently streams microphone audio to listeners over local Wi-Fi.';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF11203A), Color(0xFF0B5D66)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            hosting ? sourceLabel : 'Ready to host',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.78),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            hosting ? settings.displayName : 'Start a session from this phone',
            style: TextStyle(
              fontFamily: SBFonts.syne,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            hosting
                ? sourceDescription
                : 'Start a session with premium low-latency local streaming.',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 14,
              height: 1.4,
              color: Colors.white.withValues(alpha: 0.82),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              _statPill('$connectedCount connected'),
              const SizedBox(width: 10),
              _statPill('$pendingCount joining'),
              const SizedBox(width: 10),
              _statPill(source.label),
            ],
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: SBColors.bg,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: _busy
                  ? null
                  : () {
                      if (hosting) {
                        unawaited(_handleStopHosting());
                      } else {
                        unawaited(_startHosting(settings));
                      }
                    },
              child: Text(
                buttonLabel,
                style: TextStyle(
                  fontFamily: SBFonts.dmSans,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statPill(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: SBFonts.dmSans,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
    );
  }

  Widget _modeCard(AudioMode selectedMode) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: SBColors.surface2,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SBColors.border1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Streaming mode',
            style: TextStyle(
              fontFamily: SBFonts.syne,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: SBColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Listeners are updated instantly when you change the mode.',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 13,
              color: SBColors.textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: AudioMode.values
                .where((mode) => mode != AudioMode.custom)
                .map(
                  (mode) => ChoiceChip(
                    label: Text(mode.label),
                    selected: selectedMode == mode,
                    onSelected: (_) => unawaited(_setMode(mode)),
                    labelStyle: TextStyle(
                      fontFamily: SBFonts.dmSans,
                      fontWeight: FontWeight.w600,
                      color: selectedMode == mode
                          ? SBColors.blue
                          : SBColors.textSecondary,
                    ),
                    selectedColor: SBColors.blueAccent,
                    backgroundColor: SBColors.surface3,
                    shape: StadiumBorder(
                      side: BorderSide(
                        color: selectedMode == mode
                            ? SBColors.blue.withValues(alpha: 0.4)
                            : SBColors.border1,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _joinCard(Session session) {
    final payload = QrService.buildPayload(session);
    final link = JoinService.buildDeepLink(session);

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SBColors.surface2,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SBColors.border1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Join this session',
            style: TextStyle(
              fontFamily: SBFonts.syne,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: SBColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${session.hostName} - ${session.ip}:${session.httpPort}',
            style: TextStyle(
              fontFamily: SBFonts.jetbrains,
              fontSize: 12,
              color: SBColors.textSecondary,
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
              ),
              child: QrImageView(
                data: payload,
                size: 180,
                eyeStyle: const QrEyeStyle(
                  color: Colors.black,
                  eyeShape: QrEyeShape.square,
                ),
                dataModuleStyle: const QrDataModuleStyle(
                  color: Colors.black,
                  dataModuleShape: QrDataModuleShape.square,
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Deep link',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: SBColors.textTertiary,
            ),
          ),
          const SizedBox(height: 6),
          SelectableText(
            link,
            style: TextStyle(
              fontFamily: SBFonts.jetbrains,
              fontSize: 11,
              color: SBColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => Clipboard.setData(ClipboardData(text: link)),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(
                'Copy link',
                style: TextStyle(
                  fontFamily: SBFonts.dmSans,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hostToolsCard(Session session, SettingsState settings) {
    final nfcEnabled = settings.nfcEnabled;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SBColors.surface2,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SBColors.border1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Host tools',
            style: TextStyle(
              fontFamily: SBFonts.syne,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: SBColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Control listeners and share this session faster.',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 13,
              color: SBColors.textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => unawaited(_resyncListeners()),
                  icon: const Icon(Icons.sync_rounded, size: 18),
                  label: Text(
                    'Resync all',
                    style: TextStyle(
                      fontFamily: SBFonts.dmSans,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: (!nfcEnabled || _nfcBusy)
                      ? null
                      : () => unawaited(_shareSessionViaNfc(session)),
                  icon: Icon(
                    _nfcBusy ? Icons.nfc_rounded : Icons.contactless_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _nfcBusy ? 'Waiting...' : 'Share NFC',
                    style: TextStyle(
                      fontFamily: SBFonts.dmSans,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (!nfcEnabled) ...[
            const SizedBox(height: 10),
            Text(
              'Enable NFC sharing in Settings to use tap-to-join from the host.',
              style: TextStyle(
                fontFamily: SBFonts.dmSans,
                fontSize: 12,
                color: SBColors.textTertiary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _devicesCard(List<ConnectedDevice> devices) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SBColors.surface2,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SBColors.border1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Listeners',
            style: TextStyle(
              fontFamily: SBFonts.syne,
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: SBColors.textPrimary,
            ),
          ),
          const SizedBox(height: 14),
          if (devices.isEmpty)
            Text(
              'No listeners yet. Once someone scans the QR code, they will appear here.',
              style: TextStyle(
                fontFamily: SBFonts.dmSans,
                fontSize: 13,
                color: SBColors.textSecondary,
              ),
            )
          else
            ...devices.map(_deviceRow),
        ],
      ),
    );
  }

  Widget _emptyDevicesCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: SBColors.surface2,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SBColors.border1),
      ),
      child: Text(
        'Start hosting to open the join server, control socket, and audio stream.',
        style: TextStyle(
          fontFamily: SBFonts.dmSans,
          fontSize: 13,
          color: SBColors.textSecondary,
        ),
      ),
    );
  }

  Widget _deviceRow(ConnectedDevice device) {
    final connected = device.status == ConnectionStatus.connected;
    final statusLabel = connected ? 'Connected' : 'Connecting';
    final statusColor = connected ? SBColors.teal : SBColors.blue;
    final volumePercent = (device.volume * 100).round();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SBColors.surface3,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SBColors.border1),
      ),
      child: Column(
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: statusColor.withValues(alpha: 0.16),
                child: Text(
                  device.displayName.isEmpty
                      ? 'L'
                      : device.displayName[0].toUpperCase(),
                  style: TextStyle(
                    fontFamily: SBFonts.syne,
                    fontWeight: FontWeight.w700,
                    color: statusColor,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.displayName,
                      style: TextStyle(
                        fontFamily: SBFonts.dmSans,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: SBColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${device.ip} - ${device.joinMethod.label}',
                      style: TextStyle(
                        fontFamily: SBFonts.dmSans,
                        fontSize: 12,
                        color: SBColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        fontFamily: SBFonts.dmSans,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: statusColor,
                      ),
                    ),
                  ),
                  if (device.latencyMs > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      '${device.latencyMs}ms',
                      style: TextStyle(
                        fontFamily: SBFonts.jetbrains,
                        fontSize: 11,
                        color: SBColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
          if (connected) ...[
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Listener volume',
                  style: TextStyle(
                    fontFamily: SBFonts.dmSans,
                    fontSize: 12,
                    color: SBColors.textSecondary,
                  ),
                ),
                Text(
                  '$volumePercent%',
                  style: TextStyle(
                    fontFamily: SBFonts.jetbrains,
                    fontSize: 12,
                    color: SBColors.textPrimary,
                  ),
                ),
              ],
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: SBColors.teal,
                inactiveTrackColor: SBColors.surface2,
                thumbColor: SBColors.teal,
                overlayColor: SBColors.teal.withValues(alpha: 0.16),
                trackHeight: 4,
              ),
              child: Slider(
                value: device.volume.clamp(0.0, 2.0),
                min: 0,
                max: 2,
                onChanged: (value) {
                  ref
                      .read(devicesProvider.notifier)
                      .setVolume(device.id, value);
                  setState(() {});
                },
                onChangeEnd: (value) =>
                    unawaited(_setDeviceVolume(device, value)),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () =>
                    unawaited(_resyncListeners(deviceId: device.id)),
                icon: const Icon(Icons.sync_rounded, size: 16),
                label: Text(
                  'Resync listener',
                  style: TextStyle(
                    fontFamily: SBFonts.dmSans,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _infoCard(String message) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SBColors.blueAccent,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SBColors.blue.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded, color: SBColors.blue),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontFamily: SBFonts.dmSans,
                fontSize: 13,
                color: SBColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorCard(String message) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SBColors.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SBColors.red.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: SBColors.red),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontFamily: SBFonts.dmSans,
                fontSize: 13,
                color: SBColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
