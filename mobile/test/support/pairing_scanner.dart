import 'dart:async';

import 'package:flutter/widgets.dart';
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

  expect(find.text('粘贴配对信息'), findsNothing);
  await tester.tap(find.text('扫描配对二维码'));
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
