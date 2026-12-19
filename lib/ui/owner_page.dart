import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/app_localizations.dart';
import '../data/order_repository.dart';
import '../data/remote_order_repository.dart';
import '../models/order.dart';
import '../state/providers.dart';
import 'format.dart';

/// 사장님 화면: 접수 → 조리 중 → 완료 칸반. 주방용이라 메뉴명은 항상 한국어.
class OwnerPage extends StatelessWidget {
  const OwnerPage({super.key});

  @override
  Widget build(BuildContext context) => const OwnerGate(child: _OwnerBoard());
}

/// 사장님 로그인이 되어 있을 때만 [child]를 보여 준다 (주문 칸반·메뉴 관리가 같이 쓴다)
class OwnerGate extends ConsumerWidget {
  const OwnerGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signedIn = ref.watch(ownerSignedInProvider);
    return switch (signedIn) {
      AsyncData(value: true) => child,
      AsyncData(value: false) => const _OwnerLogin(),
      AsyncError() => const _OwnerLogin(),
      _ => const Center(child: CircularProgressIndicator()),
    };
  }
}

class _OwnerLogin extends ConsumerStatefulWidget {
  const _OwnerLogin();

  @override
  ConsumerState<_OwnerLogin> createState() => _OwnerLoginState();
}

class _OwnerLoginState extends ConsumerState<_OwnerLogin> {
  bool _busy = false;
  bool _failed = false;

  Future<void> _login() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await ref.read(orderRepositoryProvider).signInDemoOwner();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Card(
          margin: const EdgeInsets.all(16),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.storefront, size: 40),
                const SizedBox(height: 8),
                Text(t.ownerLoginTitle, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(t.ownerLoginBody, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                if (_failed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(t.loginFailed, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ),
                FilledButton.icon(
                  key: const Key('demo-owner-login'),
                  onPressed: _busy ? null : _login,
                  icon: const Icon(Icons.login),
                  label: Text(t.ownerLoginButton),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OwnerBoard extends ConsumerWidget {
  const _OwnerBoard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final lang = ref.watch(langProvider);
    final ordersAsync = ref.watch(ordersProvider);
    final orders = ordersAsync.value ?? const <Order>[]; // 연결이 끊겨도 마지막 목록은 계속 보여 준다
    final now = DateTime.now();
    final today = orders
        .where((o) => o.createdAt.year == now.year && o.createdAt.month == now.month && o.createdAt.day == now.day)
        .toList();
    final total = today.fold(0, (s, o) => s + o.total);
    final sold = <String, int>{};
    for (final o in today) {
      for (final l in o.lines) {
        sold[l.nameKo] = (sold[l.nameKo] ?? 0) + l.qty;
      }
    }
    final top = (sold.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(3).toList();
    final labels = {
      OrderStatus.received: t.statusReceived,
      OrderStatus.cooking: t.statusCooking,
      OrderStatus.served: t.statusServed,
    };

    Widget column(OrderStatus status) {
      final list = orders.where((o) => o.status == status).toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('${labels[status]} (${list.length})', style: Theme.of(context).textTheme.titleMedium),
          ),
          for (final o in list) _OrderCard(order: o),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 760;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (ordersAsync.hasError)
              Card(
                key: const Key('owner-offline'),
                color: Theme.of(context).colorScheme.errorContainer,
                child: ListTile(
                  leading: const Icon(Icons.wifi_off),
                  title: Text(t.reconnecting),
                  trailing: TextButton(onPressed: () => ref.invalidate(ordersProvider), child: Text(t.retry)),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    t.todaySummary(today.length, won(total, lang)),
                    key: const Key('owner-summary'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: Text(t.resetDemo),
                  onPressed: orders.isEmpty
                      ? null
                      : () async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              content: Text(t.resetConfirm),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t.cancel)),
                                FilledButton(
                                  key: const Key('confirm-reset'),
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: Text(t.delete),
                                ),
                              ],
                            ),
                          );
                          if (ok == true && context.mounted) {
                            await runOwnerAction(context, ref, () => ref.read(orderRepositoryProvider).clear());
                          }
                        },
                ),
              ],
            ),
            if (top.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  key: const Key('top-today'),
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(t.topToday, style: Theme.of(context).textTheme.labelLarge),
                    for (final (i, e) in top.indexed)
                      Chip(visualDensity: VisualDensity.compact, label: Text('${i + 1}. ${e.key} ${e.value}')),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(child: Text(t.kitchenNote, style: Theme.of(context).textTheme.bodySmall)),
                TextButton.icon(
                  key: const Key('table-qr'),
                  icon: const Icon(Icons.qr_code_2),
                  label: Text(t.tableQr),
                  onPressed: () => showDialog<void>(context: context, builder: (_) => const _TableQrDialog()),
                ),
                if (ref.watch(orderRepositoryProvider) is RemoteOrderRepository)
                  TextButton(onPressed: () => ref.read(orderRepositoryProvider).signOut(), child: Text(t.signOut)),
              ],
            ),
            const SizedBox(height: 8),
            if (orders.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Center(child: Text(t.noOrders)),
              )
            else if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final s in OrderStatus.values)
                    Expanded(
                      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: column(s)),
                    ),
                ],
              )
            else
              for (final s in OrderStatus.values) column(s),
          ],
        );
      },
    );
  }
}

/// 사장님 버튼 동작 공통 처리: 실패하면 알려 주고, 로그인이 끊겼으면 로그인 화면으로 돌려보낸다
Future<void> runOwnerAction(BuildContext context, WidgetRef ref, Future<void> Function() action) async {
  final t = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    await action();
  } on OwnerSessionExpired {
    await ref.read(orderRepositoryProvider).signOut();
    if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(t.sessionExpired)));
  } catch (_) {
    if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(t.actionFailed)));
  }
}

class _OrderCard extends ConsumerStatefulWidget {
  const _OrderCard({required this.order});
  final Order order;

  @override
  ConsumerState<_OrderCard> createState() => _OrderCardState();
}

class _OrderCardState extends ConsumerState<_OrderCard> {
  bool _busy = false; // 응답 오기 전에 또 누르지 않게

  Future<void> _advance() async {
    setState(() => _busy = true);
    await runOwnerAction(context, ref, () => ref.read(orderRepositoryProvider).advance(widget.order.id));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final t = AppLocalizations.of(context);
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    final action = switch (order.status) {
      OrderStatus.received => t.startCooking,
      OrderStatus.cooking => t.markServed,
      OrderStatus.served => null,
    };
    return Card(
      key: Key('order-${order.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('#${order.shortCode}', style: theme.textTheme.titleMedium),
                const SizedBox(width: 8),
                Text(t.tableLabel(order.table)),
                const Spacer(),
                Text(DateFormat.Hm().format(order.createdAt), style: theme.textTheme.bodySmall),
              ],
            ),
            const SizedBox(height: 6),
            for (final l in order.lines) Text('${l.nameKo} × ${l.qty}'),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(won(order.total, lang), style: theme.textTheme.titleSmall),
                const Spacer(),
                if (action != null)
                  FilledButton.tonal(
                    key: Key('advance-${order.id}'),
                    onPressed: _busy ? null : _advance,
                    child: Text(action),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 테이블별 QR — 휴대폰으로 찍으면 ?table=N 손님 화면이 열린다
class _TableQrDialog extends StatelessWidget {
  const _TableQrDialog();

  static Uri linkFor(int table) {
    final base = Uri.base;
    return Uri(
      scheme: base.scheme,
      host: base.host,
      port: base.port,
      path: base.path,
      queryParameters: {'table': '$table'},
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.tableQr),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(t.tableQrHint),
              const SizedBox(height: 12),
              Wrap(
                spacing: 16,
                runSpacing: 16,
                alignment: WrapAlignment.center,
                children: [
                  for (final table in [1, 2, 3, 4])
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        QrImageView(data: linkFor(table).toString(), size: 140, backgroundColor: Colors.white),
                        Text(t.tableLabel(table)),
                        SelectableText(linkFor(table).toString(), style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}
