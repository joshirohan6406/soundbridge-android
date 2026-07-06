import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../core/theme.dart';
import '../../models/audio_mode.dart';
import '../../models/audio_zone.dart';
import '../../models/chat_message.dart';
import '../../models/join_method.dart';
import '../../models/now_playing.dart';
import '../../models/session.dart';
import '../../providers/chat_provider.dart';
import '../../providers/network_stats_provider.dart';
import '../../providers/now_playing_provider.dart';
import '../../providers/playback_provider.dart';
import '../../providers/zone_provider.dart';
import '../../services/audio/client/audio_player_service.dart';
import '../../services/audio/client/equalizer_service.dart';
import '../../services/audio/client/jitter_buffer.dart';
import '../../services/audio/client/opus_decoder_service.dart';
import '../../services/audio/client/packet_scheduler.dart';
import '../../services/audio/client/udp_receiver.dart';
import '../../services/audio/client/wav_recorder.dart';
import '../../services/background/foreground_service_controller.dart';
import '../../services/logging/sb_logger.dart';
import '../../services/network/client/clock_sync_service.dart';
import '../../services/network/client/http_handshake_client.dart';
import '../../services/network/client/network_monitor.dart';
import '../../services/network/client/websocket_client.dart';
import '../../services/storage/preferences_service.dart';
import 'widgets/connection_status_bar.dart';
import 'widgets/latency_badge.dart';
import 'widgets/visualizer_zone.dart';

class ListenerScreen extends ConsumerStatefulWidget {
  const ListenerScreen({super.key});

  @override
  ConsumerState<ListenerScreen> createState() => _ListenerScreenState();
}

class _ListenerScreenState extends ConsumerState<ListenerScreen>
    with WidgetsBindingObserver {
  Session? _session;
  final JoinMethod _joinMethod = JoinMethod.qr;
  final WebSocketClient _wsClient = WebSocketClient();
  final UdpReceiver _udpReceiver = UdpReceiver();
  final ClockSyncService _clockSync = ClockSyncService();
  final NetworkMonitor _networkMonitor = NetworkMonitor();
  final HttpHandshakeClient _handshakeClient = HttpHandshakeClient();
  final AudioPlayerService _audioPlayer = AudioPlayerService();
  final OpusDecoderService _decoder = OpusDecoderService();
  final String _deviceId = const Uuid().v4();
  late JitterBuffer _jitterBuffer;
  late PacketScheduler _packetScheduler;
  double _volume = 1.0;
  int _playbackChannels = SBConstants.stereoChannels;
  int _playbackSampleRate = SBConstants.sampleRate;
  String _codec = SBConstants.codecPcm16;
  String _displayName = 'My Phone';
  String? _connectionMessage;
  bool _playbackPipelineActive = false;
  bool _playbackSuspendedForLifecycle = false;
  final EqualizerService _eqService = EqualizerService();
  final WavRecorder _wavRecorder = WavRecorder();
  // ignore: prefer_final_fields
  bool _isRecording = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _jitterBuffer = JitterBuffer(
      targetDepthMs: SBConstants.bufferMusic,
      maxDepthMs: 140,
      minDepthMs: 40,
    );
    _packetScheduler = PacketScheduler(
      jitterBuffer: _jitterBuffer,
      clockSync: _clockSync,
      sampleRate: _playbackSampleRate,
      channels: _playbackChannels,
    );
    _networkMonitor.onStats = (latencyMs, jitterMs) {
      ref.read(networkStatsProvider.notifier).update(latencyMs, jitterMs);
      _jitterBuffer.adapt(jitterMs);
    };
    _packetScheduler.onPacketReady = _playPacket;
    _packetScheduler.onUnderrun = _audioPlayer.enqueuePcm;
    // Wire Opus PLC for smooth gap concealment.
    _packetScheduler.onPlcRequest = () => _decoder.decodePlc(
          sampleRate: _playbackSampleRate,
          channels: _playbackChannels,
        );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final args = GoRouterState.of(context).extra;
      if (args is Session) {
        _session = args;
        unawaited(_connect());
      }
    });
  }

  Future<void> _connect() async {
    if (_session == null) {
      return;
    }

    ref.read(playbackProvider.notifier).setConnecting(
          _session!.hostName,
          _joinMethod,
        );

    try {
      _displayName = await PreferencesService.getDisplayName();

      final joinResponse = await _handshakeClient.join(
        session: _session!,
        deviceId: _deviceId,
        displayName: _displayName,
        joinMethod: _joinMethod.name,
      );

      final negotiatedMode =
          AudioMode.fromName(joinResponse['mode'] as String? ?? 'music');
      _playbackSampleRate = (joinResponse['sampleRate'] as num?)?.toInt() ??
          SBConstants.sampleRate;
      _playbackChannels = (joinResponse['channels'] as num?)?.toInt() ??
          SBConstants.stereoChannels;
      _codec = joinResponse['codec'] as String? ?? SBConstants.codecPcm16;
      _jitterBuffer.flush();
      _configureBufferForMode(negotiatedMode);
      ref.read(playbackProvider.notifier).setMode(negotiatedMode);

      await _clockSync.sync(_session!.ip, _session!.httpPort);
      await _audioPlayer.start(
        sampleRate: _playbackSampleRate,
        channels: _playbackChannels,
      );
      await _audioPlayer.setVolume(_volume);

      _packetScheduler = PacketScheduler(
        jitterBuffer: _jitterBuffer,
        clockSync: _clockSync,
        sampleRate: _playbackSampleRate,
        channels: _playbackChannels,
      );
      _packetScheduler.onPacketReady = _playPacket;
      _packetScheduler.onUnderrun = _audioPlayer.enqueuePcm;
      _packetScheduler.onPlcRequest = () => _decoder.decodePlc(
            sampleRate: _playbackSampleRate,
            channels: _playbackChannels,
          );

      // Initialize EQ for this audio format.
      _eqService.init(sampleRate: _playbackSampleRate, channels: _playbackChannels);

      _wsClient.onConnected = () {
        ref.read(playbackProvider.notifier).setConnected();
        if (mounted) {
          setState(() {
            _connectionMessage = null;
          });
        }
        _wsClient.send({
          'type': SBConstants.msgJoinConfirm,
          'deviceId': _deviceId,
          'displayName': _displayName,
          'joinMethod': _joinMethod.name,
        });
        _networkMonitor.startReporting(_wsClient.send, _deviceId);
      };

      _wsClient.onDisconnected = () {
        ref.read(playbackProvider.notifier).setReconnecting();
        if (mounted) {
          setState(() {
            _connectionMessage =
                'Trying to reconnect to the host on the same Wi-Fi network.';
          });
        }
      };

      _wsClient.onReconnectAttempt = (attempt) {
        if (mounted) {
          setState(() {
            _connectionMessage = 'Reconnect attempt $attempt in progress...';
          });
        }
      };

      _wsClient.onReconnectFailed = () {
        ref.read(playbackProvider.notifier).setDisconnected();
        if (mounted) {
          setState(() {
            _connectionMessage =
                'The host could not be reached again. Move closer or rejoin the session.';
          });
        }
      };

      _wsClient.onMessage = (data) {
        final type = data['type'] as String? ?? '';
        if (type == SBConstants.msgJoinAck) {
          final mode = AudioMode.fromName(data['mode'] as String? ?? 'music');
          _codec = data['codec'] as String? ?? _codec;
          _playbackSampleRate =
              (data['sampleRate'] as num?)?.toInt() ?? _playbackSampleRate;
          _playbackChannels =
              (data['channels'] as num?)?.toInt() ?? _playbackChannels;
          _configureBufferForMode(mode);
          ref.read(playbackProvider.notifier).setMode(mode);
        } else if (type == SBConstants.msgModeChange) {
          final mode = data['mode'] as String? ?? 'music';
          _jitterBuffer.flush();
          final nextMode = AudioMode.fromName(mode);
          _configureBufferForMode(nextMode);
          ref.read(playbackProvider.notifier).setMode(nextMode);
        } else if (type == SBConstants.msgResync) {
          _jitterBuffer.flush();
        } else if (type == SBConstants.msgSetVolume) {
          final vol = (((data['volume'] as num?)?.toDouble() ?? 1.0).clamp(
            0.0,
            2.0,
          )).toDouble();
          setState(() => _volume = vol);
          ref.read(playbackProvider.notifier).setVolume(vol);
          unawaited(_audioPlayer.setVolume(vol));
        } else if (type == SBConstants.msgSessionEnd) {
          if (mounted) {
            setState(() {
              _connectionMessage = 'The host ended this session.';
            });
          }
          unawaited(_disconnect());
          if (mounted) {
            context.go('/home');
          }
        } else if (type == SBConstants.msgChat) {
          final msg = ChatMessage.fromJson(data);
          ref.read(chatProvider.notifier).addMessage(msg);
        } else if (type == SBConstants.msgNowPlaying) {
          final np = NowPlaying.fromJson(data);
          ref.read(nowPlayingProvider.notifier).state = np;
        } else if (type == SBConstants.msgZoneAssign) {
          final zoneId = data['zoneId'] as String? ?? '';
          ref.read(activeZoneIdProvider.notifier).state = zoneId;
        } else if (type == SBConstants.msgZoneUpdate) {
          final zone = AudioZone.fromJson(data);
          ref.read(zoneProvider.notifier).updateZone(zone);
        } else if (type == SBConstants.msgSyncPulse) {
          // Re-sync clock on host pulse.
          if (_session != null) {
            unawaited(_clockSync.sync(_session!.ip, _session!.httpPort));
          }
        }
      };

      _udpReceiver.onPacket = (packet) {
        final receivedAtHostUs =
            DateTime.now().microsecondsSinceEpoch + _clockSync.offsetUs;
        _networkMonitor.recordPacket(packet.timestampUs, receivedAtHostUs);
        _networkMonitor.recordSequence(packet.sequenceNumber);
        _jitterBuffer.insert(packet);
      };

      await _udpReceiver.start(port: _session!.audioPort);
      _packetScheduler.start();
      _playbackPipelineActive = true;
      _playbackSuspendedForLifecycle = false;
      await _wsClient.connect(_session!.ip, _session!.controlPort);

      // Start foreground service to keep audio alive in background.
      await ForegroundServiceController.start(
        mode: ref.read(playbackProvider).mode.label,
        hostName: _session!.hostName,
      );
      SBLogger.instance.info('Listener', 'Connected to ${_session!.hostName}');
    } catch (e) {
      SBLogger.instance.error('Listener', 'Connection failed', error: e);
      ref.read(playbackProvider.notifier).setDisconnected();
      if (mounted) {
        setState(() {
          _connectionMessage =
              'Connection failed. Check the invite details and stay on the same Wi-Fi network.';
        });
      }
    }
  }

  Future<void> _playPacket(packet) async {
    final pcmBytes = await _decoder.decode(
      packet.opusData,
      codec: _codec,
      sampleRate: _playbackSampleRate,
      channels: packet.channels,
    );
    // Apply EQ processing.
    final processed = _eqService.process(pcmBytes);
    // Record if active.
    if (_isRecording) {
      unawaited(_wavRecorder.write(processed));
    }
    await _audioPlayer.enqueuePcm(processed);
  }

  Future<void> _disconnect() async {
    if (!_playbackPipelineActive && !_playbackSuspendedForLifecycle) {
      // Already disconnected — avoid double-cleanup crash.
      return;
    }
    _playbackPipelineActive = false;
    _playbackSuspendedForLifecycle = false;

    // Each step is independently guarded — a failure in one must not
    // prevent cleanup of the others.
    try { _packetScheduler.stop(); } catch (_) {}
    try { _networkMonitor.stopReporting(); } catch (_) {}

    try { await _wsClient.disconnect(); } catch (e) {
      SBLogger.instance.debug('Listener', 'WS disconnect error', error: e);
    }
    try { await _udpReceiver.stop(); } catch (e) {
      SBLogger.instance.debug('Listener', 'UDP stop error', error: e);
    }
    try { await _audioPlayer.stop(); } catch (e) {
      SBLogger.instance.debug('Listener', 'AudioPlayer stop error', error: e);
    }
    try { _clockSync.dispose(); } catch (e) {
      SBLogger.instance.debug('Listener', 'ClockSync dispose error', error: e);
    }
    try { _jitterBuffer.flush(); } catch (_) {}
    try { _decoder.dispose(); } catch (e) {
      SBLogger.instance.debug('Listener', 'Decoder dispose error', error: e);
    }
    try { await _wavRecorder.stop(); } catch (_) {}
    try { await ForegroundServiceController.stop(); } catch (e) {
      SBLogger.instance.debug('Listener', 'FG service stop error', error: e);
    }

    try {
      ref.read(networkStatsProvider.notifier).reset();
      ref.read(playbackProvider.notifier).reset();
      ref.read(chatProvider.notifier).clear();
    } catch (_) {}

    SBLogger.instance.info('Listener', 'Disconnected');
  }

  void _configureBufferForMode(AudioMode mode) {
    final targetDepthMs = mode.bufferMs;
    _jitterBuffer.setTargetDepth(targetDepthMs);
  }

  Future<void> _handleLifecyclePause() async {
    if (!_playbackPipelineActive || _playbackSuspendedForLifecycle) {
      return;
    }
    _playbackSuspendedForLifecycle = true;
    _packetScheduler.stop();
    _jitterBuffer.flush();
    ref.read(playbackProvider.notifier).setBackground(true);
    if (mounted) {
      setState(() {
        _connectionMessage =
            'Playback is paused while the app is in the background.';
      });
    }
  }

  Future<void> _handleLifecycleResume() async {
    if (!_playbackPipelineActive || !_playbackSuspendedForLifecycle) {
      return;
    }

    ref.read(playbackProvider.notifier).setBackground(false);
    _jitterBuffer.flush();
    if (_session != null) {
      try {
        await _clockSync.sync(_session!.ip, _session!.httpPort);
      } catch (_) {}
      if (!_wsClient.isConnected) {
        unawaited(_wsClient.connect(_session!.ip, _session!.controlPort));
      }
    }
    _packetScheduler.start();
    _playbackSuspendedForLifecycle = false;
    if (mounted) {
      setState(() {
        _connectionMessage = null;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      unawaited(_handleLifecyclePause());
      return;
    }

    if (state == AppLifecycleState.resumed) {
      unawaited(_handleLifecycleResume());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Must run cleanup asynchronously since dispose() is synchronous.
    // Mark as inactive immediately to prevent callbacks from firing.
    _playbackPipelineActive = false;
    try { _packetScheduler.stop(); } catch (_) {}
    try { _networkMonitor.stopReporting(); } catch (_) {}
    // Schedule async cleanup — can't await in dispose().
    scheduleMicrotask(() async {
      try { await _wsClient.disconnect(); } catch (_) {}
      try { await _udpReceiver.stop(); } catch (_) {}
      try { await _audioPlayer.stop(); } catch (_) {}
      try { _clockSync.dispose(); } catch (_) {}
      try { _decoder.dispose(); } catch (_) {}
      try { await _wavRecorder.stop(); } catch (_) {}
      try { await ForegroundServiceController.stop(); } catch (_) {}
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playback = ref.watch(playbackProvider);
    final stats = ref.watch(networkStatsProvider);

    return Scaffold(
      backgroundColor: SBColors.bg,
      body: SafeArea(
        child: Column(
          children: [
            _topRow(playback, stats),
            const SizedBox(height: 8),
            _nowListening(playback),
            const SizedBox(height: 16),
            ConnectionStatusBar(
              status: playback.status,
              message: _connectionMessage,
            ),
            const SizedBox(height: 16),
            const VisualizerZone(),
            const SizedBox(height: 20),
            _statsRow(stats),
            const SizedBox(height: 20),
            _volumeControl(),
            const SizedBox(height: 16),
            _equalizerButton(),
            const Spacer(),
            _leaveButton(),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _topRow(PlaybackState playback, NetworkStats stats) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            'via ${playback.joinMethod.label} join',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 12,
              color: SBColors.textSecondary,
            ),
          ),
          LatencyBadge(latencyMs: stats.latencyMs),
        ],
      ),
    );
  }

  Widget _nowListening(PlaybackState playback) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        children: [
          Text(
            'Now listening',
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 11,
              color: SBColors.textTertiary,
              letterSpacing: 0.1,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _session?.hostName ?? 'Connecting...',
            style: TextStyle(
              fontFamily: SBFonts.syne,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: SBColors.textPrimary,
              letterSpacing: -0.5,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: SBColors.blueAccent,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: SBColors.blue.withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.graphic_eq_rounded,
                  color: SBColors.blue,
                  size: 14,
                ),
                const SizedBox(width: 6),
                Text(
                  '${playback.mode.label} mode',
                  style: TextStyle(
                    fontFamily: SBFonts.dmSans,
                    fontSize: 12,
                    color: SBColors.blue,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statsRow(NetworkStats stats) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: _statBox(
              value: '${stats.latencyMs}ms',
              label: 'Latency',
              valueColor: latencyColor(stats.latencyMs),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _statBox(
              value: stats.qualityLabel,
              label: 'Quality',
              valueColor: SBColors.teal,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _statBox(
              value: '${_jitterBuffer.targetDepthMs}ms',
              label: 'Buffer',
              valueColor: SBColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statBox({
    required String value,
    required String label,
    required Color valueColor,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SBColors.surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SBColors.border1),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontFamily: SBFonts.jetbrains,
              fontSize: 18,
              color: valueColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 11,
              color: SBColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _volumeControl() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'My volume',
                style: TextStyle(
                  fontFamily: SBFonts.dmSans,
                  fontSize: 13,
                  color: SBColors.textSecondary,
                ),
              ),
              Text(
                '${(_volume * 100).round()}%',
                style: TextStyle(
                  fontFamily: SBFonts.jetbrains,
                  fontSize: 13,
                  color: SBColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: SBColors.blue,
              inactiveTrackColor: SBColors.surface3,
              thumbColor: SBColors.blue,
              overlayColor: SBColors.blueAccent,
              trackHeight: 4,
            ),
            child: Slider(
              value: _volume,
              min: 0,
              max: 2,
              onChanged: (value) {
                setState(() => _volume = value);
                ref.read(playbackProvider.notifier).setVolume(value);
                unawaited(_audioPlayer.setVolume(value));
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _equalizerButton() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: GestureDetector(
        onTap: () => context.push('/equalizer'),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: SBColors.surface2,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: SBColors.border2),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.tune_rounded,
                color: SBColors.textPrimary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                'Open equalizer',
                style: TextStyle(
                  fontFamily: SBFonts.dmSans,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: SBColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _leaveButton() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: GestureDetector(
        onTap: () async {
          await _disconnect();
          if (mounted) {
            context.go('/home');
          }
        },
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: SBColors.red.withValues(alpha: 0.4),
            ),
          ),
          child: Text(
            'Leave session',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: SBFonts.dmSans,
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: SBColors.red,
            ),
          ),
        ),
      ),
    );
  }
}
