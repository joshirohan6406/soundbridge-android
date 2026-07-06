import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../core/constants.dart';
import '../../../models/connection_status.dart';
import '../../../models/join_method.dart';
import '../../session/session_manager.dart';

class WebSocketServer {
  WebSocketServer({
    required SessionManager sessionManager,
  }) : _sessionManager = sessionManager;

  final SessionManager _sessionManager;
  String codec = SBConstants.codecOpus;
  int sampleRate = SBConstants.sampleRate;
  int channels = SBConstants.monoChannels;

  HttpServer? _server;
  final Map<String, WebSocket> _socketsByDevice = {};
  final Map<WebSocket, String> _deviceBySocket = {};
  final Map<WebSocket, String> _ipBySocket = {};

  bool get isRunning => _server != null;

  void configureAudio({
    required int sampleRate,
    required int channels,
    String codec = SBConstants.codecOpus,
  }) {
    this.sampleRate = sampleRate;
    this.channels = channels;
    this.codec = codec;
  }

  Future<void> start({int port = SBConstants.controlPort}) async {
    if (_server != null) return;

    _server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      port,
      shared: true,
    );

    unawaited(
      _server!.forEach((request) async {
        if (!WebSocketTransformer.isUpgradeRequest(request)) {
          request.response
            ..statusCode = HttpStatus.notFound
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'error': 'websocket_required'}));
          await request.response.close();
          return;
        }

        final ip = _normalizeIp(
          request.connectionInfo?.remoteAddress.address ?? '',
        );
        final socket = await WebSocketTransformer.upgrade(request);
        _ipBySocket[socket] = ip;
        _listenToSocket(socket);
      }),
    );
  }

  void _listenToSocket(WebSocket socket) {
    socket.listen(
      (message) {
        if (message is! String) return;
        try {
          final data = jsonDecode(message) as Map<String, dynamic>;
          _handleMessage(socket, data);
        } catch (_) {}
      },
      onDone: () => _handleDisconnect(socket),
      onError: (_) => _handleDisconnect(socket),
      cancelOnError: true,
    );
  }

  void _handleMessage(WebSocket socket, Map<String, dynamic> data) {
    final type = data['type'] as String? ?? '';

    if (type == SBConstants.msgPing) {
      _sendRaw(
        socket,
        {
          'type': SBConstants.msgPong,
          'timestamp': data['timestamp'],
        },
      );
      return;
    }

    if (type == SBConstants.msgJoinConfirm) {
      final deviceId = data['deviceId'] as String? ?? '';
      if (deviceId.isEmpty) return;

      final displayName = data['displayName'] as String? ?? 'Listener';
      final joinMethodName =
          data['joinMethod'] as String? ?? JoinMethod.qr.name;
      final joinMethod = JoinMethod.values.firstWhere(
        (value) => value.name == joinMethodName,
        orElse: () => JoinMethod.qr,
      );
      final ip = _ipBySocket[socket] ?? '';

      _sessionManager.registerDevice(
        deviceId: deviceId,
        displayName: displayName,
        ip: ip,
        joinMethod: joinMethod,
      );
      _sessionManager.setDeviceStatus(deviceId, ConnectionStatus.connected);

      final existingSocket = _socketsByDevice[deviceId];
      if (existingSocket != null && existingSocket != socket) {
        unawaited(existingSocket.close());
      }
      _socketsByDevice[deviceId] = socket;
      _deviceBySocket[socket] = deviceId;

      _sendRaw(
        socket,
        {
          'type': SBConstants.msgJoinAck,
          'mode': _sessionManager.currentSession?.mode.name ?? 'music',
          'sampleRate': sampleRate,
          'channels': channels,
          'codec': codec,
        },
      );
      return;
    }

    if (type == SBConstants.msgLatencyReport) {
      final deviceId = data['deviceId'] as String? ?? _deviceBySocket[socket];
      final latencyMs = (data['latencyMs'] as num?)?.toInt();
      if (deviceId != null && latencyMs != null) {
        _sessionManager.updateLatency(deviceId, latencyMs);
      }
    }
  }

  void broadcast(Map<String, dynamic> data) {
    for (final socket in _socketsByDevice.values) {
      _sendRaw(socket, data);
    }
  }

  void sendTo(String deviceId, Map<String, dynamic> data) {
    final socket = _socketsByDevice[deviceId];
    if (socket == null) return;
    _sendRaw(socket, data);
  }

  Future<void> stop({bool notifyClients = false}) async {
    if (notifyClients) {
      broadcast({'type': SBConstants.msgSessionEnd});
    }

    final sockets = _socketsByDevice.values.toList(growable: false);
    _socketsByDevice.clear();
    _deviceBySocket.clear();
    _ipBySocket.clear();

    for (final socket in sockets) {
      try {
        await socket.close();
      } catch (_) {}
    }

    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  void _handleDisconnect(WebSocket socket) {
    final deviceId = _deviceBySocket.remove(socket);
    _ipBySocket.remove(socket);
    if (deviceId != null) {
      _socketsByDevice.remove(deviceId);
      _sessionManager.removeDevice(deviceId, reason: 'socket_closed');
    }
  }

  void _sendRaw(WebSocket socket, Map<String, dynamic> data) {
    try {
      socket.add(jsonEncode(data));
    } catch (_) {}
  }

  String _normalizeIp(String ip) {
    if (ip.startsWith('::ffff:')) {
      return ip.substring(7);
    }
    return ip;
  }
}
