import 'dart:async';

import 'package:flutter/material.dart';

import '../../app.dart';
import '../../core/i18n/i18n.dart';
import '../../core/runtime/chat_engine.dart';
import '../../core/runtime/voice_pipeline.dart';
import '../../core/services/app_services.dart';
import '../models/models_screen.dart';

/// Multi-turn chat with the active local model.
///
/// The conversation is persisted in the user DB (see [ChatEngine]); the
/// answer streams into its bubble token by token and can be stopped.
/// Without an active model the screen says so honestly and offers the
/// way to the Models screen instead of pretending to work.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, this.onOpenModels});

  /// Optional: switch the surrounding shell to the Models tab (used
  /// from the home module grid). When null, the screen pushes its own
  /// Models route instead.
  final VoidCallback? onOpenModels;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  StreamSubscription<String>? _sub;
  AppServices? _services;
  bool _loaded = false;
  bool _listening = false;

  /// Latest snapshot of the answer currently being generated (the
  /// engine's send-stream delivers cumulative snapshots); null when no
  /// generation is running.
  String? _streamingText;

  AppServices get _svc => _services ?? AppScope.of(context);
  ChatEngine get _engine => _svc.chatEngine;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = AppScope.of(context);
      _load();
    }
  }

  Future<void> _load() async {
    await _engine.load();
    if (!mounted) return;
    setState(() => _loaded = true);
    _scrollToBottom();
  }

  @override
  void dispose() {
    // Leaving the chat stops a running generation; the partial answer
    // is persisted with its stopped flag by the engine.
    if (_engine.isGenerating) unawaited(_engine.stop());
    _sub?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _engine.isGenerating || !_svc.hasActiveChatModel) {
      return;
    }
    _input.clear();
    setState(() => _streamingText = '');
    _scrollToBottom();
    try {
      await _sub?.cancel();
      _sub = _engine.send(text).listen(
        (snapshot) {
          if (mounted) setState(() => _streamingText = snapshot);
          _scrollToBottom();
        },
        onError: (Object _) {
          if (!mounted) return;
          setState(() => _streamingText = null);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.tr('chat.error'))),
          );
        },
        onDone: () {
          if (mounted) setState(() => _streamingText = null);
        },
      );
    } on Object {
      if (!mounted) return;
      setState(() => _streamingText = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('chat.error'))),
      );
    }
  }

  Future<void> _toggleMic() async {
    final stt = _svc.stt;
    if (_listening) {
      await stt.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }
    final available = await stt.initialize();
    if (!mounted) return;
    if (!available) {
      // initialize() also triggers the system permission request; a
      // missing permission afterwards is reported as such, mirroring
      // VoicePipeline.handleVoice.
      final permitted = await stt.hasPermission();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(permitted ? 'voice.unavailable' : 'voice.mic_denied'),
          ),
        ),
      );
      return;
    }
    setState(() => _listening = true);
    final outcome = await stt.listen();
    if (!mounted) return;
    setState(() => _listening = false);
    if (outcome.hasText) {
      // Dictation fills the input field; the user reviews and sends.
      _input.text = outcome.text!;
      _input.selection = TextSelection.collapsed(
        offset: _input.text.length,
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tr(switch (outcome.failure) {
            SttFailure.permissionDenied => 'voice.mic_denied',
            SttFailure.unavailable => 'voice.unavailable',
            SttFailure.languageUnsupported => 'voice.stt_language_unsupported',
            _ => 'voice.not_recognized',
          }),
        ),
      ),
    );
  }

  Future<void> _newConversation() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(dialogContext.tr('chat.new_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.tr('common.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.tr('common.delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _sub?.cancel();
    await _engine.newConversation();
    if (mounted) setState(() => _streamingText = null);
  }

  void _openModels() {
    final callback = widget.onOpenModels;
    if (callback != null) {
      Navigator.of(context).pop();
      callback();
    } else {
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ModelsScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final messages = _engine.history;
    final generating = _engine.isGenerating;
    final streaming = _streamingText;
    final hasModel = _svc.hasActiveChatModel;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('chat.title')),
        actions: [
          if (messages.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: context.tr('chat.new_conversation'),
              onPressed: generating ? null : _newConversation,
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _buildBody(messages, generating, streaming, hasModel),
          ),
          if (hasModel) _buildInputBar(generating),
        ],
      ),
    );
  }

  Widget _buildBody(
    List<ChatMessage> messages,
    bool generating,
    String? streaming,
    bool hasModel,
  ) {
    if (!_loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!hasModel) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.smart_toy_outlined, size: 48),
              const SizedBox(height: 16),
              Text(
                context.tr('chat.no_model'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _openModels,
                icon: const Icon(Icons.smart_toy_outlined),
                label: Text(context.tr('chat.open_models')),
              ),
            ],
          ),
        ),
      );
    }
    if (messages.isEmpty && !generating) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.tr('chat.empty_hint'),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final itemCount = messages.length + (generating ? 1 : 0);
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      itemCount: itemCount,
      itemBuilder: (context, index) {
        if (index >= messages.length) {
          // The streaming bubble for the answer being generated.
          return _Bubble(
            key: const ValueKey('chat-streaming'),
            isUser: false,
            child: streaming == null || streaming.isEmpty
                ? Text(context.tr('voice.thinking'))
                : Text(streaming),
          );
        }
        final message = messages[index];
        return _Bubble(
          isUser: message.role == ChatRole.user,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(message.text),
              if (message.stopped)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    context.tr('chat.stopped'),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildInputBar(bool generating) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              icon: Icon(_listening ? Icons.mic : Icons.mic_none_outlined),
              onPressed: generating ? null : _toggleMic,
            ),
            Expanded(
              child: TextField(
                controller: _input,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(
                  hintText: context.tr('chat.input_hint'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            if (generating)
              FilledButton.icon(
                onPressed: () async {
                  await _engine.stop();
                  if (mounted) setState(() => _streamingText = null);
                },
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(context.tr('common.stop')),
              )
            else
              FilledButton.icon(
                onPressed: _send,
                icon: const Icon(Icons.send_outlined),
                label: Text(context.tr('voice.send')),
              ),
          ],
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({super.key, required this.isUser, required this.child});

  final bool isUser;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: child,
      ),
    );
  }
}
