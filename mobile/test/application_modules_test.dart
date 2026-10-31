import 'dart:async';

import 'package:xon/data.dart';
import 'package:xon/features/chat/composer_controller.dart';
import 'package:xon/features/projects/project_conversation_catalog.dart';
import 'package:xon/features/voice/voice_conversation_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory.dart';
import 'support/server_api.dart' show Api;
import 'support/voice_conversation.dart'
    show ConversationVoice, ConversationRoom, ConversationApi, flush;

class DelayedCatalogApi extends Api {
  final listing = Completer<Json>();
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (method == 'GET' && path == '/v1/workspaces') return listing.future;
    if (method == 'PATCH') {
      return {
        'workspace': {'id': 'p', 'name': body!['name']},
      };
    }
    return super.request(method, path, body);
  }
}

ComposerContext composeContext(
  ServerApi api,
  String prefix,
  String model,
  String mode,
) => ComposerContext(
  api: api,
  prefix: prefix,
  conversationId: 'c1',
  workspaceId: 'p',
  readyToSend: true,
  canRetry: true,
  attachmentsAvailable: true,
  conversationTitles: false,
  approvalModesAvailable: true,
  modelSelectionAvailable: true,
  tracing: true,
  approvalMode: mode,
  selectedModel: model,
);
ComposerController composer(
  MemoryCache cache,
  ComposerContext Function() context,
  List<Object> failures, {
  Future<void> Function(Json)? accepted,
}) => ComposerController(
  cache: cache,
  readContext: context,
  saveLocal: cache.write,
  onConversationCreated: (_) async {},
  onRunAccepted: accepted ?? (_) async {},
  refreshAfterSubmit: () async {},
  onFailure: failures.add,
  notify: () {},
  clearError: () {},
);
void main() {
  testWidgets(
    'draft debounce retains its original host scope and disposal cancels a later save',
    (tester) async {
      final cache = MemoryCache(), api = Api(), failures = <Object>[];
      var prefix = 'computer-a';
      final c = composer(
        cache,
        () => composeContext(api, prefix, 'm', 'assist'),
        failures,
      );
      try {
        c.setDraft('A', source: 'voice_draft');
        prefix = 'computer-b';
        await tester.pump(const Duration(milliseconds: 300));
        expect(cache.values['computer-a:draft:c1'], 'A');
        expect(cache.values.containsKey('computer-b:draft:c1'), isFalse);
        expect(c.source, 'voice_draft');
        c.setDraft('B');
        c.dispose();
        await tester.pump(const Duration(milliseconds: 300));
        expect(cache.values.containsKey('computer-b:draft:c1'), isFalse);
      } finally {
        c.dispose();
        api.close();
      }
    },
  );
  test('lost submit response retains source, model, approval and request ID for retry', () async {
    final cache = MemoryCache(),
        api = Api()..timeoutNext = true,
        failures = <Object>[];
    var model = 'model-a', mode = 'assist';
    Json? accepted;
    final c = composer(
      cache,
      () => composeContext(api, 'computer', model, mode),
      failures,
      accepted: (run) async {
        accepted = run;
      },
    );
    try {
      c.draft = 'test';
      c.source = 'voice_conversation';
      expect(await c.send(), isFalse);
      final id = c.pending!['clientRequestId'];
      expect(cache.values['computer:pending:c1']['clientRequestId'], id);
      model = 'model-b';
      mode = 'full';
      await c.retryPending();
      expect(api.submissions.length, 2);
      expect(api.submissions[1], api.submissions[0]);
      expect(api.submissions.last['model'], 'model-a');
      expect(api.submissions.last['approvalMode'], 'assist');
      expect(api.submissions.last['inputSource'], 'voice_conversation');
      expect(accepted?['requestId'], id);
      expect(c.pending, isNull);
      expect(c.draft, isEmpty);
      expect(failures.single, isA<TimeoutException>());
    } finally {
      c.dispose();
      api.close();
    }
  });
  test(
    'catalog rejects a delayed listing older than a successful rename',
    () async {
      final api = DelayedCatalogApi(), cache = MemoryCache();
      final catalog = ProjectConversationCatalog(
        cache: cache,
        readContext: () => CatalogContext(
          api: api,
          identity: null,
          prefix: 'computer',
          conversationId: 'c1',
          selectionGeneration: 0,
          online: true,
          disposed: false,
          sending: false,
          hasActiveRun: false,
          hasPending: false,
          conversationTitles: true,
          titleSuggestions: true,
          conversationDeletion: true,
          workspacePathPlanning: true,
          workspaceRenaming: true,
          workspaceDeletion: true,
        ),
        saveLocal: cache.write,
        removeLocalConversation: (_) async {},
        newConversation: (_) async {},
        cancelDraftForKey: (_) {},
        cacheCurrent: () {},
        notify: () {},
      );
      catalog.workspaces = [
        {'id': 'p', 'name': 'Old'},
      ];
      final stale = catalog.refreshWorkspaces();
      await catalog.renameWorkspace('p', 'New', 'Old');
      api.listing.complete({
        'workspaces': [
          {'id': 'p', 'name': 'Old'},
        ],
      });
      await stale;
      expect(catalog.workspaces.single['name'], 'New');
      expect(cache.values['computer:workspaces'].single['name'], 'New');
      api.close();
    },
  );
  test(
    'voice owner ignores a late recognition after end without invoking send',
    () async {
      final audio = ConversationRoom()..completeOnCancel = false;
      final api = ConversationApi();
      var foreground = true, sends = 0;
      final drafts = <String>[];
      late VoiceConversationController c;
      c = VoiceConversationController(
        voice: ConversationVoice(),
        livekit: audio,
        readContext: () => VoiceConversationContext(
          api: api,
          identity: ServerIdentity(Uri.parse('https://127.0.0.1'), 'A' * 64),
          online: true,
          configured: true,
          foreground: foreground,
          disposed: false,
          tracing: false,
          hasWorkspace: true,
          pending: false,
          sending: false,
          recoveryBlocked: false,
          hasDraft: false,
          activeRun: null,
          messages: [],
          interactions: [],
        ),
        notify: () => c.contextChanged(),
        setVoiceDraft: drafts.add,
        sendVoiceDraft: () async {
          sends++;
          return true;
        },
        respondToQuestion: (_, _) async => true,
        saveAutoRead: (_) async {},
      );
      try {
        c.livekitAvailable = true;
        await c.prepareLiveKit('c1');
        await c.startVoiceConversation();
        await flush();
        expect(audio.recordings.length, 1);
        foreground = false;
        await c.endVoiceConversation('background');
        audio.recordings.single.complete('late');
        await flush();
        expect(sends, 0);
        expect(drafts, isEmpty);
        expect(c.dialogueActive, isFalse);
      } finally {
        c.dispose();
        api.close();
      }
    },
  );
}
