import 'package:xon/controller.dart';
import 'package:xon/data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory.dart';

class RecordingReplyController extends ChatController {
  Json? spoken;
  RecordingReplyController()
    : super(cache: MemoryCache(), identities: MemoryIdentity());
  @override
  Future<void> readMessage(Json message) async => spoken = message;
}
