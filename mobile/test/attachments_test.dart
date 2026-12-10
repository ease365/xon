import 'dart:async';
import 'dart:io';

import 'package:xon/data.dart';
import 'package:xon/core/attachments/attachment_files.dart';
import 'package:xon/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/server_api.dart' show Api, create;

class AttachmentApi extends Api {
  final uploads = <Json>[];
  bool loseUpload = false;
  @override
  Future<Json> request(String method, String path, [Json? body]) async {
    if (path == '/v1/host') {
      return {
        'capabilities': {'attachments': true},
      };
    }
    if (method == 'PUT' && path.contains('/attachments/')) {
      uploads.add(Json.of(body!));
      if (loseUpload) {
        loseUpload = false;
        throw TimeoutException('response lost');
      }
      return {'id': path.split('/').last};
    }
    return super.request(method, path, body);
  }
}

Future<Json> localAttachment() async {
  final directory = await Directory.systemTemp.createTemp(
    'xon-attachment-test',
  );
  addTearDown(() => directory.delete(recursive: true));
  final file = File('${directory.path}/example.txt');
  await file.writeAsString('attachment content');
  return {
    'id': '11111111-1111-4111-8111-111111111111',
    'name': 'example.txt',
    'mediaType': 'text/plain',
    'path': file.path,
    'size': await file.length(),
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('attachment pruning waits for the picker and keeps durable and live references', () async {
    const channel = MethodChannel('xon/test-attachment-files');
    final broker =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final picked = Completer<Json>();
    final pruned = <Set<String>>[];
    broker.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pickAttachment') return picked.future;
      expect(call.method, 'pruneAttachments');
      pruned.add((call.arguments as List).cast<String>().toSet());
      return null;
    });
    addTearDown(() => broker.setMockMethodCallHandler(channel, null));
    final live = <String>{}, saved = {'saved-draft', 'unknown-send'};
    final files = AttachmentFiles(
      channel: channel,
      readSavedPaths: () async => saved,
    );
    final selection = files.choose('file', (value) async {
      live.add(value['path'] as String);
    }, () => live);
    final cleanup = files.prune(() => live);
    await Future<void>.delayed(Duration.zero);
    expect(pruned, isEmpty);
    picked.complete({'path': 'picked'});
    await Future.wait([selection, cleanup]);
    expect(pruned, List.filled(2, {...saved, 'picked'}));
    live.clear();
    await files.prune(() => live);
    expect(pruned.last, saved);
  });
  test('attachment-only message uploads before submission; lost task response retries without reuploading a local file', () async {
    final api = AttachmentApi();
    final controller = create(api);
    addTearDown(controller.dispose);
    await controller.restore();
    final attachment = await localAttachment();
    await controller.addAttachment(attachment);
    api.timeoutNext = true;
    expect(await controller.send(), false);
    expect(api.uploads.length, 1);
    expect(api.submissions.single['text'], '');
    expect(api.submissions.single['attachmentIds'], [attachment['id']]);
    expect(controller.pending, isNotNull);
    expect(controller.draftAttachments.length, 1);
    await File(attachment['path'] as String).delete();
    await controller.reconnect();
    await controller.retryPending();
    expect(api.uploads.length, 1);
    expect(api.submissions.length, 2);
    expect(api.submissions.last, api.submissions.first);
    expect(controller.pending, isNull);
    expect(controller.draftAttachments, isEmpty);
    expect(
      await controller.cache.read(
        'attachments:${controller.identity!.fingerprint}:draft:c1',
      ),
      isNull,
    );
  });

  test('upload failure leaves editable draft, stable attachment ID and no pending task; conversation drafts stay separate', () async {
    final api = AttachmentApi();
    final controller = create(api);
    addTearDown(controller.dispose);
    await controller.restore();
    final attachment = await localAttachment();
    await controller.addAttachment(attachment);
    controller.setDraft('Please inspect');
    api.loseUpload = true;
    expect(await controller.send(), false);
    expect(controller.pending, isNull);
    expect(api.submissions, isEmpty);
    expect(controller.draftAttachments.single['id'], attachment['id']);
    await controller.newConversation();
    expect(controller.draftAttachments, isEmpty);
    await controller.select('c1');
    expect(controller.draftAttachments.single['id'], attachment['id']);
    await controller.removeAttachment(attachment['id'] as String);
    expect(controller.draftAttachments, isEmpty);
    expect(controller.draft, 'Please inspect');
  });

  test('old Server cannot silently omit an attachment and empty/oversize/count limits are explicit', () async {
    final api = Api();
    final controller = create(api);
    addTearDown(controller.dispose);
    await controller.restore();
    final attachment = await localAttachment();
    await expectLater(
      controller.addAttachment({...attachment, 'size': 0}),
      throwsA(isA<ApiFailure>()),
    );
    await expectLater(
      controller.addAttachment({...attachment, 'size': 10 * 1024 * 1024 + 1}),
      throwsA(isA<ApiFailure>()),
    );
    for (var i = 0; i < 5; i++) {
      await controller.addAttachment({...attachment, 'id': 'attachment-$i'});
    }
    await expectLater(
      controller.addAttachment(attachment),
      throwsA(isA<ApiFailure>()),
    );
    expect(await controller.send(), false);
    expect(controller.error, contains('更新电脑端'));
    expect(api.submissions, isEmpty);
    expect(controller.draftAttachments.length, 5);
  });

  test('returning from the camera keeps a deliberately opened new conversation and its attachment draft', () async {
    final api = AttachmentApi();
    final controller = create(api);
    addTearDown(controller.dispose);
    await controller.restore();
    await controller.newConversation();
    final attachment = await localAttachment();
    await controller.addAttachment(attachment);
    await controller.foreground(false);
    await controller.foreground(true);
    expect(controller.conversationId, isNull);
    expect(controller.draftAttachments.single['id'], attachment['id']);
  });

  testWidgets(
    'plus opens photo/gallery/file sources, cancellation preserves text, selecting a file creates a removable chip',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = AttachmentApi(), c = create(api);
      addTearDown(c.dispose);
      await c.restore();
      c.setDraft('Keep draft');
      final sources = <String>[];
      const channel = MethodChannel('xon/device');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method != 'pickAttachment') return null;
        sources.add(call.arguments as String);
        if (call.arguments != 'file') return null;
        return {
          'id': 'one',
          'name': 'example.txt',
          'mediaType': 'text/plain',
          'path': '/test/example.txt',
          'size': 18,
        };
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await tester.pumpWidget(XonApp(controller: c));
      for (final source in ['拍照', '相册', '文件']) {
        await tester.tap(find.byTooltip('添加附件'));
        await tester.pumpAndSettle();
        expect(find.text('拍照'), findsOneWidget);
        expect(find.text('相册'), findsOneWidget);
        expect(find.text('文件'), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        final camera = find.byKey(const ValueKey('attachment-source:camera'));
        final gallery = find.byKey(const ValueKey('attachment-source:gallery'));
        final file = find.byKey(const ValueKey('attachment-source:file'));
        expect(
          tester.getTopLeft(camera).dy,
          greaterThan(
            tester
                .getBottomLeft(find.byKey(const ValueKey('message-composer')))
                .dy,
          ),
        );
        expect(tester.getTopLeft(camera).dy, tester.getTopLeft(gallery).dy);
        expect(tester.getTopLeft(file).dy, tester.getTopLeft(gallery).dy);
        expect(
          tester.getSize(camera).width,
          closeTo(tester.getSize(file).width, .1),
        );
        expect(
          tester.getCenter(camera).dx,
          lessThan(tester.getCenter(gallery).dx),
        );
        expect(
          tester.getCenter(gallery).dx,
          lessThan(tester.getCenter(file).dx),
        );
        await tester.tap(find.text(source));
        await tester.pumpAndSettle();
      }
      expect(sources, ['camera', 'gallery', 'file']);
      expect(c.draft, 'Keep draft');
      expect(find.textContaining('example.txt'), findsOneWidget);
      await tester.tap(find.byTooltip('移除附件'));
      await tester.pumpAndSettle();
      expect(c.draftAttachments, isEmpty);
      expect(find.text('Keep draft'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'inline attachment cards close with the toggle, back, typing or conversation change',
    (tester) async {
      final c = create(AttachmentApi());
      addTearDown(c.dispose);
      await c.restore();
      await tester.pumpWidget(XonApp(controller: c));
      Future<void> open() async {
        await tester.tap(find.byTooltip('添加附件'));
        await tester.pumpAndSettle();
        expect(find.text('拍照'), findsOneWidget);
      }

      await open();
      await tester.tap(find.byTooltip('收起附件'));
      await tester.pumpAndSettle();
      expect(find.text('拍照'), findsNothing);
      await open();
      await tester.runAsync(() => tester.binding.handlePopRoute());
      await tester.pumpAndSettle();
      expect(find.text('拍照'), findsNothing);
      await open();
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      expect(find.text('拍照'), findsNothing);
      await open();
      await tester.runAsync(() => c.newConversation());
      await tester.pumpAndSettle();
      expect(find.text('拍照'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cards wait for keyboard dismissal and fit a small screen with large text',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 220);
      tester.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final c = create(AttachmentApi());
      addTearDown(c.dispose);
      await c.restore();
      c.setDraft(List.generate(6, (i) => '第 $i 行文字').join('\n'));
      await tester.pumpWidget(XonApp(controller: c));
      await tester.tap(find.byTooltip('添加附件'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('attachment-sources')), findsNothing);
      tester.view.viewInsets = const FakeViewPadding();
      await tester.pumpAndSettle();
      expect(find.text('拍照'), findsOneWidget);
      expect(find.text('相册'), findsOneWidget);
      expect(find.text('文件'), findsOneWidget);
      expect(
        tester
            .getBottomLeft(find.byKey(const ValueKey('attachment-sources')))
            .dy,
        lessThanOrEqualTo(640),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
