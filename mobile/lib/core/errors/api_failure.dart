import 'failure_messages.dart';

class ApiFailure implements Exception {
  final String code;
  ApiFailure(this.code);
  @override
  String toString() => apiFailureMessage(code);
}
