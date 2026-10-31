import '../../data.dart';

/// A view over durable originals; never substitutes the executor's Markdown.
class VoiceTurn {
  final String id;
  final String userText;
  final List<Json> narrations;
  const VoiceTurn(this.id, this.userText, this.narrations);
}

List<VoiceTurn> voiceTranscript(
  List<Json> messages,
  List<Json> runs,
  List<Json> narrations,
) {
  final ids = <String>{
    for (final r in runs)
      if (r['voiceSessionId'] != null ||
          r['inputSource'] == 'voice_conversation')
        r['id'] as String,
    for (final n in narrations) n['runId'] as String,
  };
  final ordered = <String>{
    for (final m in messages)
      if (m['role'] == 'user' && ids.contains(m['runId'])) m['runId'] as String,
    ...ids,
  };
  return [
    for (final id in ordered)
      VoiceTurn(
        id,
        messages
            .where((m) => m['role'] == 'user' && m['runId'] == id)
            .map((m) => m['text'] as String? ?? '')
            .join('\n'),
        narrations.where((n) => n['runId'] == id).toList(),
      ),
  ];
}
