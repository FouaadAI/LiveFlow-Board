/// Prompt/output policy for local LLMs.
///
/// Qwen 3.5 models switch into a hidden "thinking" mode by default, which
/// wastes tokens and latency on this device. The documented soft switch is
/// the `/no_think` prefix. Gemma models do not have that switch (and thinking
/// is disabled where the template supports it, handled on the native side).
bool modelSupportsThinkingToggle(String family) =>
    family.toLowerCase().contains('qwen');

String prepareLlmPrompt({required String prompt, required String family}) {
  if (!modelSupportsThinkingToggle(family)) return prompt;
  if (prompt.trimLeft().startsWith('/no_think')) return prompt;
  return '/no_think\n$prompt';
}

/// Removes leaked reasoning blocks (`<think>...</think>`), echoed
/// `/no_think` markers and surrounding whitespace from model output.
String sanitizeLlmOutput(String raw) {
  var out = raw.replaceAll(
    RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
    '',
  );
  final open = out.toLowerCase().indexOf('<think>');
  if (open >= 0) out = out.substring(0, open);
  out = out.replaceAll(RegExp(r'^\s*/no_think\s*'), '');
  out = out.replaceAll(RegExp(r'^\s*<\|[^>]+\|>\s*'), '');
  return out.trim();
}
