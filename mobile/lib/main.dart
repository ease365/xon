import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'controller.dart';
import 'core/attachments/attachment_files.dart';
import 'connection_diagnostics.dart';
import 'data.dart';
import 'features/chat/presentation/chat_palette.dart';
import 'screens.dart' show ChatScreen;

Future<String?> readInstalledAppVersion() async {
  try {
    final value = await const MethodChannel('xon/device')
        .invokeMethod<String>('appVersion');
    return value == null || value.trim().isEmpty ? null : value;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final cache = await SqliteCache.open();
  final diagnostics = ConnectionDiagnostics(
    appVersion: await readInstalledAppVersion(),
    file: File(
      '${File(cache.database.path).parent.path}/connection-diagnostics.json',
    ),
    networkReader: () async => Map<String, dynamic>.from(
      await const MethodChannel('xon/device')
              .invokeMapMethod<String, dynamic>('networkSnapshot') ??
          {},
    ),
  );
  await diagnostics.restore();
  diagnostics.record('app_start');
  final controller = ChatController(
    cache: cache,
    identities: SecureIdentityStore(),
    diagnostics: diagnostics,
    attachmentFiles: AttachmentFiles(
      readSavedPaths: cache.attachmentPaths,
      onCleanupFailure: () => diagnostics.record('attachment_cleanup_failed'),
    ),
  );
  if (Platform.isAndroid) {
    controller.watchDefaultNetwork(
      const EventChannel('xon/default-network').receiveBroadcastStream(),
    );
  }
  runApp(XonApp(controller: controller));
  await controller.restore();
}

class XonApp extends StatelessWidget {
  final ChatController controller;
  const XonApp({super.key, required this.controller});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Xon',
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: Colors.white,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff202123),
        primary: const Color(0xff202123),
        surface: Colors.white,
        onSurfaceVariant: muted,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        centerTitle: false,
        titleTextStyle: pageTitleStyle,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        dragHandleColor: Color(0xffdedee3),
        dragHandleSize: Size(34, 4),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: InputBorder.none,
      ),
      dividerColor: const Color(0xffeeeeef),
    ),
    home: ChatScreen(controller: controller),
  );
}
