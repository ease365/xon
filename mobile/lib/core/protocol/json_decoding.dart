import 'dart:convert';

import '../json.dart';
import '../errors/failure_details.dart';

T decodeProtocol<T>(T Function() decode) {
  try {
    return decode();
  } on FormatException {
    throw const ProtocolFailure();
  } on TypeError {
    throw const ProtocolFailure();
  }
}

Json decodeJsonObject(String text) =>
    decodeProtocol(() => jsonDecode(text) as Json);
List<Json> jsonRecords(dynamic value) => decodeProtocol(
  () => value is List
      ? value.map((item) => Map<String, dynamic>.from(item as Map)).toList()
      : <Json>[],
);
