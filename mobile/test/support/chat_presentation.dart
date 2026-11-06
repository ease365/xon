import 'package:xon/controller.dart';
import 'package:xon/connection_diagnostics.dart';
import 'package:xon/data.dart';

import 'memory.dart';

class PresentationController extends ChatController {
  PresentationController({ConnectionDiagnostics? diagnostics})
    : super(
        cache: MemoryCache(),
        identities: MemoryIdentity(),
        diagnostics: diagnostics,
      ) {
    identity = presentationIdentity;
  }
  void refresh() => notifyListeners();
}

final presentationIdentity = ServerIdentity(
  Uri.parse('https://192.0.2.10:8765'),
  'A' * 64,
);

PresentationController setup({ConnectionDiagnostics? diagnostics}) =>
    PresentationController(diagnostics: diagnostics)
      ..conversationId = 'c1'
      ..messages = [
        {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '第一问'},
        {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '第一段回答'},
        {'id': 'a2', 'runId': 'r1', 'role': 'assistant', 'text': '最后一段回答'},
        {'id': 'u2', 'runId': 'r2', 'role': 'user', 'text': '第二问'},
        {'id': 'a3', 'runId': 'r2', 'role': 'assistant', 'text': '第二轮回答'},
      ];
