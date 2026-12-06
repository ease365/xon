import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

Future<void> scanPairingCode(WidgetTester tester, String payload) async {
  final previous = MobileScannerPlatform.instance;
  final scanner = _PairingScanner();
  MobileScannerPlatform.instance = scanner;
  addTearDown(() async {
    MobileScannerPlatform.instance = previous;
    await scanner.captures.close();
  });

  final sheet = find.byType(BottomSheet);
  final scan = find.descendant(of: sheet, matching: find.text('扫描配对二维码'));
  expect(scan, findsOneWidget);
  expect(find.byType(MobileScanner), findsNothing);
  expect(
    find.descendant(of: sheet, matching: find.byType(SegmentedButton<String>)),
    findsNothing,
  );
  expect(find.text('粘贴配对信息'), findsNothing);
  await tester.tap(scan);
  await tester.pumpAndSettle();
  expect(find.byType(MobileScanner), findsOneWidget);
  scanner.captures.add(
    BarcodeCapture(
      barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: payload)],
    ),
  );
  await tester.pump();
}

class _PairingScanner extends MobileScannerPlatform {
  final captures = StreamController<BarcodeCapture?>.broadcast();

  @override
  Stream<BarcodeCapture?> get barcodesStream => captures.stream;

  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();

  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();

  @override
  Widget buildCameraView() => const SizedBox.expand();

  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async =>
      const MobileScannerViewAttributes(
        cameraDirection: CameraFacing.back,
        currentTorchMode: TorchState.off,
        size: Size(640, 480),
      );

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}
