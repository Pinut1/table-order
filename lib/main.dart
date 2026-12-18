import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/order_repository.dart';
import 'l10n/app_localizations.dart';
import 'state/providers.dart';
import 'ui/home_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [
        orderRepositoryProvider.overrideWith((ref) {
          final repo = LocalOrderRepository(prefs);
          ref.onDispose(repo.dispose);
          return repo;
        }),
      ],
      child: const TableOrderApp(),
    ),
  );
}

class TableOrderApp extends ConsumerWidget {
  const TableOrderApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return MaterialApp(
      title: '한끼식당 테이블오더',
      debugShowCheckedModeBanner: false,
      locale: Locale(lang),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFE8642C)), useMaterial3: true),
      home: const HomePage(),
    );
  }
}
