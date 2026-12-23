import 'package:material_ui/material_ui.dart';
import 'package:repetier_live_tester/src/repetier_tester_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const RepetierTesterApp());
}

class RepetierTesterApp extends StatelessWidget {
  const RepetierTesterApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Repetier Live Tester',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff087e8b),
        brightness: Brightness.light,
      ),
      useMaterial3: true,
    ),
    home: const RepetierTesterPage(),
  );
}
