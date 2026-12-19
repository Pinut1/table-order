import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import 'data/menu_repository.dart';
import 'data/order_repository.dart';
import 'data/remote_order_repository.dart';
import 'l10n/app_localizations.dart';
import 'state/providers.dart';
import 'ui/home_page.dart';

// 빌드할 때 --dart-define 으로 넣는다. 없으면 기기 안에만 저장하는 데모 모드.
// anon 키는 원래 공개되는 값이다 (권한은 DB의 RLS·owners 표가 막는다). 데모 사장님 비밀번호는 서버에만 있다.
const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final remote = _supabaseUrl.isNotEmpty && _supabaseAnonKey.isNotEmpty;
  if (remote) await Supabase.initialize(url: _supabaseUrl, publishableKey: _supabaseAnonKey);
  runApp(
    ProviderScope(
      overrides: [
        if (remote)
          menuRepositoryProvider.overrideWith((ref) => RemoteMenuRepository(supabase: Supabase.instance.client)),
        orderRepositoryProvider.overrideWith((ref) {
          if (remote) {
            return RemoteOrderRepository(supabase: Supabase.instance.client);
          }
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
