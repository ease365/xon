import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data.dart';
import 'assistant_feed.dart';

class AssistantStandby {
  static const platform = MethodChannel('xon/assistant-standby');
  static const background = MethodChannel('xon/assistant-background');

  static Future<Json> state() async {
    try {
      return await platform.invokeMapMethod<String, dynamic>('state') ?? {};
    } on MissingPluginException {
      return {};
    }
  }

  static Future<bool> start(ServerIdentity identity) async =>
      !identity.usingRelay &&
      (await platform.invokeMethod<bool>('start', identity.toJson()) ?? false);

  static Future<void> stop() async {
    try {
      await platform.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Other platforms have in-app calls.
    }
  }

  static Future<String?> takeCall() async {
    try {
      return await platform.invokeMethod<String>('takeCall');
    } on MissingPluginException {
      return null;
    }
  }
}

// Runs in the engine owned by the native foreground service. Keep credentials
// in memory and use the same pinning as the foreground API.
@pragma('vm:entry-point')
Future<void> runAssistantStandby() async {
  WidgetsFlutterBinding.ensureInitialized();
  final raw = await AssistantStandby.background
      .invokeMapMethod<String, dynamic>('identity');
  if (raw == null) return;
  final identity = ServerIdentity.fromJson(raw);
  if (identity.usingRelay) return;
  final api = PinnedServerApi(identity);
  final feed = AssistantFeed();
  feed.addListener(() {
    unawaited(
      AssistantStandby.background.invokeMethod<void>('offers', {
        'online': feed.online,
        'calls': feed.offers,
      }),
    );
  });
  AssistantStandby.background.setMethodCallHandler((call) async {
    if (call.method == 'decline') {
      final id = call.arguments as String;
      try {
        await api.request('POST', '/v1/assistant/calls/$id', {
          'action': 'decline',
        });
        return true;
      } catch (_) {
        return false;
      }
    }
    if (call.method == 'stop') {
      feed.dispose();
      api.close();
    }
    return null;
  });
  feed.connect(api);
}
