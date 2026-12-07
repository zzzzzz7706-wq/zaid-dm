import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/app_theme.dart';
import 'data/local/settings_storage.dart';
import 'presentation/providers/app_providers.dart';
import 'presentation/screens/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (Platform.isAndroid) {
    FlutterForegroundTask.initCommunicationPort();
  }

  final storage = SettingsStorage();
  final initialSettings = await storage.loadSettings();

  runApp(
    ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(initialSettings),
      ],
      child: const ZaidDmApp(),
    ),
  );
}

class ZaidDmApp extends ConsumerWidget {
  const ZaidDmApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);

    return WithForegroundTask(
      child: MaterialApp(
        title: 'Zaid DM',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: settings.themeMode,
        locale: const Locale('ar'),
        supportedLocales: const [
          Locale('ar'),
          Locale('en'),
        ],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const HomeScreen(),
      ),
    );
  }
}
