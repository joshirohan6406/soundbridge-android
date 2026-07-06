import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import '../../../models/audio_packet.dart';
import '../../../core/constants.dart';

class UdpReceiver {
  RawDatagramSocket? _socket;
  void Function(AudioPacket packet)? onPacket;

  Future<void> start({int port = SBConstants.audioPort}) async {
    _socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
    );

    _socket!.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = _socket!.receive();
        if (dg != null) {
          final packet = AudioPacket.fromBytes(
            Uint8List.fromList(dg.data),
          );
          if (packet != null) {
            onPacket?.call(packet);
          }
        }
      }
    });
  }

  Future<void> stop() async {
    _socket?.close();
    _socket = null;
  }
}
