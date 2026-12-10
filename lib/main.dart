import 'package:material_ui/material_ui.dart';

import 'app/controller.dart';
import 'app/strings.dart';
import 'app/ui/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = await AppController.create();
  runApp(PortalApp(controller: controller));
}

const portalBlue = Color(0xFF1E5EFF);

class PortalApp extends StatelessWidget {
  const PortalApp({super.key, required this.controller});
  final AppController controller;

  ThemeData _theme(Brightness b) => ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: portalBlue, brightness: b),
        useMaterial3: true,
      );

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: S.appName,
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: ThemeMode.system,
        home: PortalShell(controller: controller),
      );
}
