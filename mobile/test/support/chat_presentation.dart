import 'package:xon/controller.dart';

import 'memory.dart';

class PresentationController extends ChatController {
  PresentationController()
    : super(cache: MemoryCache(), identities: MemoryIdentity());
  void refresh() => notifyListeners();
}

PresentationController setup() => PresentationController()
  ..conversationId = 'c1'
  ..messages = [
    {'id': 'u1', 'runId': 'r1', 'role': 'user', 'text': '第一问'},
    {'id': 'a1', 'runId': 'r1', 'role': 'assistant', 'text': '第一段回答'},
    {'id': 'a2', 'runId': 'r1', 'role': 'assistant', 'text': '最后一段回答'},
    {'id': 'u2', 'runId': 'r2', 'role': 'user', 'text': '第二问'},
    {'id': 'a3', 'runId': 'r2', 'role': 'assistant', 'text': '第二轮回答'},
  ];
