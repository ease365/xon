import 'dart:async';

import 'package:xon/features/voice/voice_input_meter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/voice_levels.dart';

void main() {
  testWidgets(
    'real frames rise, low noise is suppressed and a stalled source falls silent',
    (tester) async {
      final meter = VoiceInputMeter(), source = TestVoiceLevels();
      addTearDown(meter.dispose);
      await meter.attach(source);
      expect(source.starts, 0);
      await meter.setEnabled(true);
      source.emit([.01, .04, .07, .05, .01, .03, .06]);
      await tester.pump(const Duration(milliseconds: 100));
      expect(meter.value.bands.every((v) => v == 0), true);
      source.emit([.2, .3, .5, .8, .5, .3, .2]);
      await tester.pump(const Duration(milliseconds: 50));
      expect(meter.value.bands[3], greaterThan(.4));
      expect(meter.value.bands[3], greaterThan(meter.value.bands[0]));
      await tester.pump(const Duration(seconds: 2));
      expect(meter.value.bands.every((v) => v == 0), true);
      expect(meter.value.unavailable, false);
      await meter.setEnabled(false);
      expect(source.stops, 1);
      source.emit(List.filled(7, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(meter.value.bands.every((v) => v == 0), true);
    },
  );

  testWidgets('hiding during delayed start cleans up and ignores late frames', (
    tester,
  ) async {
    final meter = VoiceInputMeter();
    final old = TestVoiceLevels()..startGate = Completer<void>();
    final fresh = TestVoiceLevels();
    addTearDown(meter.dispose);
    await meter.attach(old);
    final starting = meter.setEnabled(true);
    await tester.pump();
    expect(old.starts, 1);
    final hidden = meter.setEnabled(false);
    old.emit(List.filled(7, 1));
    old.startGate!.complete();
    await starting;
    await hidden;
    expect(old.stops, 1);
    await meter.attach(fresh);
    await meter.setEnabled(true);
    old.emit(List.filled(7, 1));
    await tester.pump(const Duration(milliseconds: 50));
    expect(meter.value.bands.every((v) => v == 0), true);
    fresh.emit(List.filled(7, .5));
    await tester.pump(const Duration(milliseconds: 50));
    expect(meter.value.bands[0], greaterThan(0));
    await meter.setEnabled(false);
  });

  testWidgets(
    'display errors are isolated, quiet and retried only on a new presentation',
    (tester) async {
      final meter = VoiceInputMeter(),
          source = TestVoiceLevels()..failStart = true;
      addTearDown(meter.dispose);
      await meter.attach(source);
      await meter.setEnabled(true);
      await tester.pump();
      expect(meter.value.unavailable, true);
      expect(source.stops, 1);
      source.emit(List.filled(7, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(meter.value.bands.every((v) => v == 0), true);
      source.failStart = false;
      await meter.setEnabled(false);
      await meter.setEnabled(true);
      source.emit([double.nan, double.infinity, -1, 10, .4, .3, .2]);
      await tester.pump(const Duration(milliseconds: 50));
      expect(meter.value.unavailable, false);
      expect(
        meter.value.bands.every((v) => v.isFinite && v >= 0 && v <= 1),
        true,
      );
      source.fail();
      await tester.pump();
      expect(meter.value.unavailable, true);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disposing while start is pending releases the eventual native subscription',
    (tester) async {
      final meter = VoiceInputMeter();
      final source = TestVoiceLevels()..startGate = Completer<void>();
      await meter.attach(source);
      final starting = meter.setEnabled(true);
      await tester.pump();
      meter.dispose();
      source.emit(List.filled(7, 1));
      source.startGate!.complete();
      await starting;
      await tester.pump();
      expect(source.stops, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
