import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../models/order.dart';
import '../state/providers.dart';
import 'customer_page.dart';
import 'menu_admin_page.dart';
import 'owner_page.dart';

/// 데모라 한 화면에서 손님 태블릿과 사장님 화면을 오가게 했다.
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  int _tab = 0;

  static const _langs = {'ko': '한국어', 'en': 'English', 'vi': 'Tiếng Việt'};

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final menu = ref.watch(menuProvider).value;
    final lang = ref.watch(langProvider);
    final linkTable = ref.watch(tableFromLinkProvider);
    final customerOnly = ref.watch(customerOnlyProvider); // QR로 들어온 손님에게는 사장님 화면을 보여 주지 않는다
    final waiting = customerOnly
        ? 0
        : ref.watch(ordersProvider).value?.where((o) => o.status != OrderStatus.served).length ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: Text(menu == null ? '' : '${menu.storeName} · ${t.tableLabel(linkTable ?? menu.table)}'),
        actions: [
          PopupMenuButton<String>(
            key: const Key('lang-menu'),
            tooltip: 'Language',
            initialValue: lang,
            onSelected: ref.read(langProvider.notifier).set,
            itemBuilder: (_) => [for (final e in _langs.entries) PopupMenuItem(value: e.key, child: Text(e.value))],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [const Icon(Icons.translate), const SizedBox(width: 6), Text(_langs[lang]!)]),
            ),
          ),
        ],
      ),
      body: customerOnly
          ? const CustomerPage()
          : IndexedStack(index: _tab, children: const [CustomerPage(), OwnerPage(), MenuAdminPage()]),
      bottomNavigationBar: customerOnly
          ? null
          : NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              destinations: [
                NavigationDestination(icon: const Icon(Icons.restaurant_menu), label: t.customerTab),
                NavigationDestination(
                  icon: Badge(
                    isLabelVisible: waiting > 0,
                    label: Text('$waiting'),
                    child: const Icon(Icons.storefront),
                  ),
                  label: t.ownerTab,
                ),
                NavigationDestination(icon: const Icon(Icons.menu_book), label: t.menuTab),
              ],
            ),
    );
  }
}
