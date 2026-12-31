import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'ui/pages/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: PulseLinkApp()));
}

class PulseLinkApp extends StatelessWidget {
  const PulseLinkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PulseLink',
      theme: ThemeData(useMaterial3: true),
      home: const HomePage(),
    );
  }
}
