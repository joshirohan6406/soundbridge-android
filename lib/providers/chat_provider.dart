import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_message.dart';

/// State notifier for in-session chat messages.
class ChatNotifier extends StateNotifier<List<ChatMessage>> {
  ChatNotifier() : super([]);

  void addMessage(ChatMessage msg) {
    state = [...state, msg];
    if (state.length > 200) state = state.sublist(state.length - 200);
  }

  /// Compose and add a message from the local user.
  ChatMessage sendLocal({
    required String senderId,
    required String senderName,
    required String text,
    bool isFromHost = false,
  }) {
    final msg = ChatMessage(
      id: const Uuid().v4(),
      senderId: senderId,
      senderName: senderName,
      text: text,
      timestamp: DateTime.now(),
      isFromHost: isFromHost,
    );
    addMessage(msg);
    return msg;
  }

  void clear() => state = [];
}

final chatProvider =
    StateNotifierProvider<ChatNotifier, List<ChatMessage>>(
  (ref) => ChatNotifier(),
);
