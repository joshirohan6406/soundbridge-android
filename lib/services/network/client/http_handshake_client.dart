import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../models/session.dart';

class HttpHandshakeClient {
  Future<Map<String, dynamic>> join({
    required Session session,
    required String deviceId,
    required String displayName,
    required String joinMethod,
    String? passwordHash,
  }) async {
    final response = await http
        .post(
          Uri.parse('http://${session.ip}:${session.httpPort}/join'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'deviceId': deviceId,
            'displayName': displayName,
            'joinMethod': joinMethod,
            'clientTimeUs': DateTime.now().microsecondsSinceEpoch,
            if (passwordHash != null && passwordHash.isNotEmpty)
              'passwordHash': passwordHash,
          }),
        )
        .timeout(const Duration(seconds: 4));

    final body = response.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(response.body) as Map<String, dynamic>;

    if (response.statusCode == 200) {
      return body;
    }

    final error = body['error'] as String? ?? 'join_failed';
    throw Exception('Join handshake failed: $error');
  }
}
