import '../json.dart';

abstract class ServerApi {
  Future<Json> request(String method, String path, [Json? body]);
  Stream<Json> events(String conversationId, int afterSeq);
  void close();
}

class EventConnectionFailure implements Exception {
  final String kind;
  final int? closeCode;
  final Object? cause;
  EventConnectionFailure(this.kind, [this.closeCode, this.cause]);
}
