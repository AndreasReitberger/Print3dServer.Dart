import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:repetier_live_tester/src/repetier_tester_page.dart';
import 'package:repetier_live_tester/src/settings_store.dart';

void main() {
  testWidgets('shows setup and read-only safety information', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RepetierTesterPage(settingsStore: _MemorySettingsStore()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Repetier Live Tester'), findsOneWidget);
    expect(find.text('Repetier server URL'), findsOneWidget);
    expect(find.text('API key'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.textContaining('Printer commands'), findsOneWidget);
    expect(find.text('HTTP sends the API key without TLS.'), findsNothing);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('requires confirmation before an HTTP connection', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RepetierTesterPage(settingsStore: _MemorySettingsStore()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).at(0),
      'http://printer.local:3344',
    );
    await tester.enterText(find.byType(TextField).at(1), 'test-key');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Connect without encryption?'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(
      find.textContaining('webcam URLs also put the key in their URLs'),
      findsOneWidget,
    );
  });
}

final class _MemorySettingsStore implements TesterSettingsStore {
  @override
  Future<SavedSettings> read() async => const SavedSettings();

  @override
  Future<void> saveUrl(String url) async {}

  @override
  Future<void> saveApiKey(String apiKey) async {}

  @override
  Future<void> forgetApiKey() async {}
}
