import '../db/app_database.dart';
import '../runtime/chat_engine.dart';

/// [ChatHistoryStore] over the writable user DB (`chat_messages` table,
/// schema v4). The chat history follows the same persistence pattern as
/// the diary and the scribe notes: it lives in the user database, so it
/// survives screen changes and app restarts, and "new conversation"
/// deletes the rows.
class DbChatHistoryStore implements ChatHistoryStore {
  DbChatHistoryStore(this._db);

  final AppDatabase _db;

  @override
  Future<List<ChatMessage>> load() async {
    final rows = await _db.listChatMessages();
    return [
      for (final row in rows)
        ChatMessage(
          id: row['id'] as int?,
          role: row['role'] == 'assistant'
              ? ChatRole.assistant
              : ChatRole.user,
          text: row['text'] as String? ?? '',
          stopped: (row['stopped'] as int? ?? 0) != 0,
          createdAt:
              DateTime.tryParse(row['created_at'] as String? ?? '') ??
                  DateTime.now().toUtc(),
        ),
    ];
  }

  @override
  Future<ChatMessage> append(ChatMessage message) async {
    final id = await _db.addChatMessage(
      role: message.role.name,
      text: message.text,
      stopped: message.stopped,
    );
    return message.copyWith(id: id);
  }

  @override
  Future<void> clear() => _db.clearChatMessages();
}
