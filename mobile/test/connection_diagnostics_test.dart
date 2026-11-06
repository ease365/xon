import 'dart:convert';
import 'dart:io';

import 'package:xon/connection_diagnostics.dart';
import 'package:xon/main.dart' show readInstalledAppVersion;
import 'package:xon/data.dart';
import 'package:xon/connection_diagnostics_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Android version lookup supports installed and unavailable values',
    () async {
      const channel = MethodChannel('xon/device');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'appVersion');
        return '1.2.3+99';
      });
      expect(await readInstalledAppVersion(), '1.2.3+99');
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'version_unavailable');
      });
      expect(await readInstalledAppVersion(), isNull);
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      expect(await readInstalledAppVersion(), isNull);
      expect(
        jsonDecode(ConnectionDiagnostics().export())['appVersion'],
        'unknown',
      );
    },
  );

  test('local Server hints exclude public, loopback and CGNAT addresses', () {
    for (final host in [
      '192.168.0.103',
      '10.0.0.1',
      '172.16.1.1',
      '172.31.255.254',
      '169.254.1.1',
      '[fd12::1]',
      '[fe80::1]',
      'host.local',
    ]) {
      expect(
        ServerIdentity(Uri.parse('https://$host'), 'A' * 64).localNetwork,
        true,
        reason: host,
      );
    }
    for (final host in [
      '172.15.1.1',
      '172.32.1.1',
      '192.169.1.1',
      '127.0.0.1',
      '[::1]',
      '100.64.0.1',
      'example.com',
    ]) {
      expect(
        ServerIdentity(Uri.parse('https://$host'), 'A' * 64).localNetwork,
        false,
        reason: host,
      );
    }
  });
  test(
    'journal rolls over, survives reopening and keeps increasing IDs',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'xon-diagnostics-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/connections.json');
      final journal = ConnectionDiagnostics(file: file);
      for (var i = 0; i < 420; i++) {
        journal.record('attempt_start', attempt: i);
      }
      await journal.flush();
      final restored = ConnectionDiagnostics(file: file);
      await restored.restore();
      expect(restored.entries.length, ConnectionDiagnostics.capacity);
      expect(restored.entries.first['attempt'], 120);
      expect(restored.entries.last['attempt'], 419);
      expect(restored.record('connected'), 421);
      await restored.flush();
      expect(await File('${file.path}.tmp').exists(), false);
      expect(await file.length(), lessThan(512 * 1024));
    },
  );

  test(
    'restoring and recording use a field whitelist without payloads',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'xon-diagnostics-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/connections.json');
      await file.writeAsString(
        jsonEncode({
          'entries': [
            {
              'id': 1,
              'time': DateTime.now().toUtc().toIso8601String(),
              'event': 'connect_failed',
              'error': 'raw error with secret',
              'token': 'secret-token',
              'body': {'prompt': 'private-chat'},
              'origin': 'https://username:password@192.168.0.1:8765/private?token=secret#private',
              'network': {
                'transport': 'wifi',
                'validated': true,
                'ssid': 'private-ssid',
              },
            },
          ],
        }),
      );
      final journal = ConnectionDiagnostics(file: file);
      await journal.restore();
      expect(journal.entries.single['origin'], 'https://192.168.0.1:8765');
      expect(journal.entries.single['network'], {
        'transport': 'wifi',
        'validated': true,
      });
      for (final secret in ['secret', 'private', 'password', 'username']) {
        expect(journal.export(), isNot(contains(secret)));
      }
    },
  );

  test(
    'a broken log file or disk write never fails a connection action',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'xon-diagnostics-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/connections.json');
      await file.writeAsString('broken json');
      final journal = ConnectionDiagnostics(file: file);
      await journal.restore();
      expect(journal.persistenceFailed, true);
      journal.record('connected');
      await journal.flush();
      expect(journal.persistenceFailed, false);
      final unavailable = ConnectionDiagnostics(
        file: File('${directory.path}/absent/connections.json'),
      );
      unavailable.record('connect_failed', error: 'timeout');
      await unavailable.flush();
      expect(unavailable.persistenceFailed, true);
      expect(unavailable.entries.single['event'], 'connect_failed');
    },
  );

  test(
    'network snapshots exclude identifiers and tolerate platform failure',
    () async {
      final journal = ConnectionDiagnostics(
        networkReader: () async => {
          'transport': 'cellular',
          'networkId': 327,
          'wifiAvailable': true,
          'wifiValidated': true,
          'ssid': 'private-ssid',
          'ip': 'private-address',
        },
      );
      final id = journal.record('attempt_start');
      await journal.captureNetwork(id);
      expect(journal.entries.last['relatedId'], id);
      expect(journal.entries.last['network'], {
        'transport': 'cellular',
        'networkId': 327,
        'wifiAvailable': true,
        'wifiValidated': true,
      });
      final failed = ConnectionDiagnostics(
        networkReader: () async => throw StateError('private-message'),
      );
      await failed.captureNetwork(1);
      expect(failed.entries.single['event'], 'network_unavailable');
      expect(failed.export(), isNot(contains('private-message')));
    },
  );

  test('error classification keeps numeric errno but drops exception text', () {
    final error = SocketException(
      'private-address',
      osError: OSError('private-message', 101),
    );
    final journal = ConnectionDiagnostics();
    journal.record(
      'connect_failed',
      error: connectionErrorKind(error),
      errno: connectionErrno(error),
    );
    expect(journal.entries.single['error'], 'socket');
    expect(journal.entries.single['errno'], 101);
    expect(journal.export(), isNot(contains('private')));
    expect(
      connectionOperation('/v1/conversations/private-id/snapshot?token=secret'),
      'snapshot',
    );
  });

  testWidgets(
    'diagnostics stay accessible offline and copy the bounded journal',
    (tester) async {
      final journal = ConnectionDiagnostics()
        ..record('retries_exhausted', attempt: 3);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: ConnectionDiagnosticsScreen(diagnostics: journal)),
      );
      expect(find.textContaining('retries_exhausted'), findsOneWidget);
      await tester.tap(find.byTooltip('复制日志'));
      await tester.pump();
      expect((jsonDecode(copied!) as Map)['entries'], journal.entries);
      expect(find.text('连接日志已复制'), findsOneWidget);
    },
  );
}
