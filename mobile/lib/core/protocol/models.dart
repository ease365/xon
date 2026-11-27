import '../json.dart';
import 'json_decoding.dart';

class ServerCapabilities {
  final Json _value;
  ServerCapabilities.fromJson(Json value) : _value = Map.of(value);
  bool supports(String key) => _value[key] == true;
  bool get agentWorkspaces => supports('agentWorkspaces');
  bool get tracing => supports('tracing');
  bool get conversationDeletion => supports('conversationDeletion');
  bool get conversationTitles => supports('conversationTitles');
  bool get titleSuggestions => supports('titleSuggestions');
  bool get permissionRules => supports('permissionRules');
  bool get approvalModes => supports('approvalModes');
  bool get modelSelection => supports('modelSelection');
  bool get attachments => supports('attachments');
  bool get workspaceManagement => supports('workspaceManagement');
  bool get workspacePathPlanning => supports('workspacePathPlanning');
  bool get workspaceDeletion => supports('workspaceDeletion');
  bool get workspaceRenaming => supports('workspaceRenaming');
}

String? computerText(dynamic value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isNotEmpty &&
          text.runes.length <= 80 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(text)
      ? text
      : null;
}

class ServerInfo {
  final ServerCapabilities capabilities;
  final String? accountName, systemName;
  final String speechProvider;
  final bool speechConfigured, livekitAvailable, xonNarrationAvailable;
  final List<Json> agents;
  final Set<String> assistantProviders;
  final bool agentSelection;
  ServerInfo._(
    this.capabilities,
    this.accountName,
    this.systemName,
    this.speechProvider,
    this.speechConfigured,
    this.livekitAvailable,
    this.agents,
    this.agentSelection,
    this.xonNarrationAvailable,
    this.assistantProviders,
  );
  factory ServerInfo.fromJson(Json value) => decodeProtocol(
    () => ServerInfo._(
      ServerCapabilities.fromJson(
        Map<String, dynamic>.from(value['capabilities'] as Map? ?? {}),
      ),
      computerText((value['computer'] as Map?)?['accountName']),
      computerText((value['computer'] as Map?)?['systemName']),
      computerText((value['speech'] as Map?)?['provider']) ?? 'volcengine',
      (value['speech'] as Map?)?['configured'] == true,
      ((value['speech'] as Map?)?['livekit'] as Map?)?['available'] == true,
      jsonRecords(value['agents']),
      (value['capabilities'] as Map?)?['agentSelection'] == true,
      ((value['speech'] as Map?)?['livekit'] as Map?)?['xonNarration'] == true,
      (((value['speech'] as Map?)?['livekit'] as Map?)?['assistant'] as List? ??
              [])
          .whereType<String>()
          .toSet(),
    ),
  );
}

/// Keep unknown fields so cached and live records survive newer Server versions.
abstract class WireRecord {
  final Json _json;
  WireRecord(Json json) : _json = Map.of(json);
  Json toJson() => Map.of(_json);
  T? field<T>(String key) => decodeProtocol(() => _json[key] as T?);
  String? get id => field<String>('id');
}

class WorkspaceRecord extends WireRecord {
  WorkspaceRecord.fromJson(super.json);
  String? get name => field<String>('name');
  String? get path => field<String>('path');
  String get provider => field<String>('provider') ?? 'claude';
  static List<WorkspaceRecord> list(dynamic value) =>
      jsonRecords(value).map(WorkspaceRecord.fromJson).toList();
}

class ConversationRecord extends WireRecord {
  ConversationRecord.fromJson(super.json);
  String? get workspaceId => field<String>('workspaceId');
  String? get title => field<String>('title');
  String? get model => field<String>('model');
  String? get providerSessionId => field<String>('providerSessionId');
  String? get titleSource => field<String>('titleSource');
  int? get titleRevision => field<int>('titleRevision');
  static List<ConversationRecord> list(dynamic value) =>
      jsonRecords(value).map(ConversationRecord.fromJson).toList();
}

class RunRecord extends WireRecord {
  RunRecord.fromJson(super.json);
  String? get requestId => field<String>('requestId');
  String? get status => field<String>('status');
  static List<RunRecord> list(dynamic value) =>
      jsonRecords(value).map(RunRecord.fromJson).toList();
}

class ConversationSnapshot extends WireRecord {
  ConversationSnapshot.fromJson(super.json);
  ConversationRecord get conversation => decodeProtocol(
    () => ConversationRecord.fromJson(
      Map<String, dynamic>.from(_json['conversation'] as Map),
    ),
  );
  int get seq => decodeProtocol(() => _json['seq'] as int);
  int get historyRevision => decodeProtocol(
    () => (_json['history'] as Map?)?['revision'] as int? ?? 0,
  );
  DateTime? get serverTime =>
      DateTime.tryParse(field<String>('serverTime') ?? '');
  List<RunRecord> get runs => RunRecord.list(_json['runs']);
  List<Json> get messages => jsonRecords(_json['messages']);
  List<Json> get narrations => jsonRecords(_json['narrations']);
  List<Json> get reasoning => jsonRecords(_json['reasoning']);
  List<Json> get interactions => jsonRecords(_json['interactions']);
  List<Json> get toolEvents => jsonRecords(_json['toolEvents']);
}
