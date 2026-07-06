import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../../core/constants.dart';
import '../../../models/connection_status.dart';
import '../../../models/join_method.dart';
import '../../session/session_manager.dart';

class HttpHandshakeServer {
  HttpHandshakeServer({
    required SessionManager sessionManager,
    this.sampleRate = SBConstants.sampleRate,
    this.channels = SBConstants.monoChannels,
  }) : _sessionManager = sessionManager;

  final SessionManager _sessionManager;
  int sampleRate = SBConstants.sampleRate;
  int channels = SBConstants.monoChannels;
  String codec = SBConstants.codecOpus;

  HttpServer? _server;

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

  Future<void> start({int port = SBConstants.httpPort}) async {
    if (_server != null) return;

    _server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      port,
      shared: true,
    );

    unawaited(
      _server!.forEach((request) async {
        try {
          await _handleRequest(request);
        } catch (_) {
          request.response
            ..statusCode = HttpStatus.internalServerError
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'error': 'internal_error'}));
          await request.response.close();
        }
      }),
    );
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final path = request.uri.path;

    if (request.method == 'GET' && path == '/time') {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'serverTimeUs': DateTime.now().microsecondsSinceEpoch,
          }),
        );
      await request.response.close();
      return;
    }

    if (request.method == 'GET' && path == '/health') {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'ok': true}));
      await request.response.close();
      return;
    }

    if (request.method == 'POST' && path == '/join') {
      await _handleJoin(request);
      return;
    }

    request.response
      ..statusCode = HttpStatus.notFound
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'error': 'not_found'}));
    await request.response.close();
  }

  Future<void> _handleJoin(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    final body = raw.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;

    final deviceId = body['deviceId'] as String? ?? '';
    final displayName = body['displayName'] as String? ?? 'Listener';
    final joinMethodValue = body['joinMethod'] as String? ?? JoinMethod.qr.name;
    final passwordHash = body['passwordHash'] as String?;
    final joinMethod = JoinMethod.values.firstWhere(
      (value) => value.name == joinMethodValue,
      orElse: () => JoinMethod.qr,
    );

    if (deviceId.isEmpty) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'missing_device_id'}));
      await request.response.close();
      return;
    }

    final error = _sessionManager.validateJoin(
      deviceId: deviceId,
      passwordHash: passwordHash,
    );
    if (error != null) {
      request.response
        ..statusCode = HttpStatus.forbidden
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': error}));
      await request.response.close();
      return;
    }

    final remoteIp =
        _normalizeIp(request.connectionInfo?.remoteAddress.address ?? '');

    _sessionManager.registerDevice(
      deviceId: deviceId,
      displayName: displayName,
      ip: remoteIp,
      joinMethod: joinMethod,
      status: ConnectionStatus.connecting,
    );

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(
        jsonEncode({
          'ok': true,
          'mode': _sessionManager.currentSession?.mode.name ?? 'music',
          'sampleRate': sampleRate,
          'channels': channels,
          'codec': codec,
        }),
      );
    await request.response.close();
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  String _normalizeIp(String ip) {
    if (ip.startsWith('::ffff:')) {
      return ip.substring(7);
    }
    return ip;
  }
}
