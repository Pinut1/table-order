import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../data/order_repository.dart';
import '../models/menu.dart';
import '../models/order.dart';
import '../services/ai_api.dart';
import '../state/providers.dart';
import 'format.dart';

class CustomerPage extends ConsumerStatefulWidget {
  const CustomerPage({super.key});

  @override
  ConsumerState<CustomerPage> createState() => _CustomerPageState();
}

class _CustomerPageState extends ConsumerState<CustomerPage> {
  String? _category; // null = 전체

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final lang = ref.watch(langProvider);
    final menuAsync = ref.watch(menuProvider);
    final textsAsync = ref.watch(menuTextsProvider(lang));

    final menu = menuAsync.value;
    final texts = textsAsync.value;
    if (menu == null || texts == null) {
      if (menuAsync.hasError || textsAsync.hasError) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(t.loadFailed),
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: () {
                  ref.invalidate(menuProvider);
                  ref.invalidate(menuTextsProvider(lang));
                },
                child: Text(t.retry),
              ),
            ],
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    final items = menu.items.where((i) => _category == null || i.category == _category).toList();
    final catLabel = {'main': t.categoryMain, 'side': t.categorySide, 'drink': t.categoryDrink};

    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: _AskBox(texts: texts)),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ChoiceChip(
                        label: Text(t.categoryAll),
                        selected: _category == null,
                        onSelected: (_) => setState(() => _category = null),
                      ),
                      for (final c in menu.categoryIds)
                        ChoiceChip(
                          label: Text(catLabel[c] ?? c),
                          selected: _category == c,
                          onSelected: (_) => setState(() => _category = c),
                        ),
                      if (texts.source != TextSource.original) _SourceBadge(texts.source),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: MediaQuery.sizeOf(context).width < 520 ? 520 : 280,
                    mainAxisExtent: _cardHeight(context, lang),
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                  ),
                  itemCount: items.length,
                  itemBuilder: (_, i) => _MenuCard(item: items[i], text: texts.of(items[i])),
                ),
              ),
            ],
          ),
        ),
        const _MyOrdersBar(),
        const _CartBar(),
      ],
    );
  }
}

/// 그리드는 칸 높이가 고정이라, 카드 안 글자 줄 높이를 실제 글자 스타일(크기 × 줄 간격 × 글자 확대 배율)로 더해서 정한다.
/// 외국어일 때는 한국어 원어명이 한 줄 더 들어간다.
const _emojiStyle = TextStyle(fontSize: 36, height: 1.2);
const _badgeStyle = TextStyle(fontSize: 18, height: 1.2);

double _cardHeight(BuildContext context, String lang) {
  final theme = Theme.of(context).textTheme;
  final scaler = MediaQuery.textScalerOf(context);
  double line(TextStyle? style) {
    final size = style?.fontSize ?? 14;
    return scaler.scale(size) * (style?.height ?? 1.2);
  }

  final text =
      line(_emojiStyle) +
      line(theme.titleMedium) +
      (lang == 'ko' ? 0 : line(theme.bodySmall)) +
      3 * line(theme.bodySmall) +
      (line(theme.titleSmall) > 36 ? line(theme.titleSmall) : 36); // 가격 줄 = 글자와 수량 버튼(36) 중 큰 쪽
  const fixed = 8 /* Card margin */ + 24 /* padding */ + 6 + 4 /* 간격 */ + 10 /* 이모지·성조 글자 여유 */;
  return fixed + text;
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge(this.source);
  final TextSource source;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final (icon, label) = switch (source) {
      TextSource.ai => (Icons.auto_awesome, t.translatedByAi),
      TextSource.server => (Icons.storefront, t.translatedByStore),
      _ => (Icons.menu_book, t.translatedFallback),
    };
    return Chip(avatar: Icon(icon, size: 16), label: Text(label), visualDensity: VisualDensity.compact);
  }
}

class _MenuCard extends ConsumerWidget {
  const _MenuCard({required this.item, required this.text});
  final MenuItem item;
  final LocalizedText text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final qty = ref.watch(cartProvider.select((c) => c[item.id] ?? 0));
    final theme = Theme.of(context);
    final soldOut = item.isSoldOut;
    final card = Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('menu-${item.id}'),
        onTap: soldOut ? null : () => ref.read(cartProvider.notifier).add(item.id),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(item.emoji, style: _emojiStyle),
                  const Spacer(),
                  if (soldOut)
                    Container(
                      key: Key('sold-out-${item.id}'),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(AppLocalizations.of(context).soldOut, style: theme.textTheme.labelMedium),
                    ),
                  if (item.tags.contains('spicy')) const Text('🌶', style: _badgeStyle),
                  if (item.tags.contains('vegetarian')) const Text('🥬', style: _badgeStyle),
                ],
              ),
              const SizedBox(height: 6),
              Text(text.name, style: theme.textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
              // 번역이 없어 이미 한국어가 나온 경우에는 같은 이름을 두 번 쓰지 않는다
              if (lang != 'ko' && text.name != item.name)
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              const SizedBox(height: 4),
              Expanded(
                child: Text(
                  text.description,
                  key: Key('desc-${item.id}'),
                  style: theme.textTheme.bodySmall,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      won(item.price, lang),
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (qty > 0) ...[
                    _QtyButton(
                      icon: Icons.remove_circle_outline,
                      onPressed: () => ref.read(cartProvider.notifier).remove(item.id),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text('$qty', key: Key('qty-${item.id}')),
                    ),
                  ],
                  _QtyButton(
                    icon: Icons.add_circle,
                    color: theme.colorScheme.primary,
                    onPressed: soldOut ? null : () => ref.read(cartProvider.notifier).add(item.id),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return soldOut ? Opacity(opacity: 0.55, child: card) : card;
  }
}

class _QtyButton extends StatelessWidget {
  const _QtyButton({required this.icon, required this.onPressed, this.color});
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: Icon(icon),
    color: color,
    iconSize: 24,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 36, height: 36),
    style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
    onPressed: onPressed,
  );
}

/// "무엇을 드시고 싶으세요?" → 서버(LLM)가 메뉴에서 최대 3개 추천
class _AskBox extends ConsumerStatefulWidget {
  const _AskBox({required this.texts});
  final MenuTexts texts;

  @override
  ConsumerState<_AskBox> createState() => _AskBoxState();
}

class _AskBoxState extends ConsumerState<_AskBox> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _ask() {
    FocusScope.of(context).unfocus(); // 휴대폰 키보드를 내려 추천 결과가 보이게
    ref.read(recommendProvider.notifier).ask(_ctrl.text);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final rec = ref.watch(recommendProvider);
    final menu = ref.watch(menuProvider).value;
    final theme = Theme.of(context);
    if (menu == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Card(
        color: theme.colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('ask-field'),
                      controller: _ctrl,
                      maxLength: 200,
                      decoration: InputDecoration(
                        hintText: t.askHint,
                        counterText: '',
                        prefixIcon: const Icon(Icons.auto_awesome),
                        filled: true,
                        fillColor: theme.colorScheme.surface,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: (_) => _ask(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('ask-button'),
                    onPressed: rec.isLoading ? null : _ask,
                    child: rec.isLoading
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(t.askButton),
                  ),
                ],
              ),
              ...switch (rec) {
                AsyncError(:final error) => [
                  const SizedBox(height: 8),
                  Text(error is RateLimited ? t.rateLimited : t.aiError, key: const Key('ask-error')),
                ],
                AsyncData(value: final r?) => [
                  const SizedBox(height: 8),
                  Text(r.fromAi ? t.aiPick : t.keywordPick, style: theme.textTheme.labelMedium),
                  if (r.message.isNotEmpty) Text(r.message),
                  if (r.picks.isEmpty && r.message.isEmpty) Text(t.noPick),
                  for (final p in r.picks)
                    if (menu.byId(p.id) case final item?)
                      ListTile(
                        key: Key('pick-${item.id}'),
                        contentPadding: EdgeInsets.zero,
                        leading: Text(item.emoji, style: const TextStyle(fontSize: 28)),
                        title: Text(widget.texts.of(item).name),
                        subtitle: p.reason.isEmpty ? null : Text(p.reason),
                        // 추천을 받은 뒤 품절됐을 수 있다 → 담기 대신 "품절"
                        trailing: item.isSoldOut
                            ? Text(t.soldOut, style: TextStyle(color: theme.colorScheme.error))
                            : IconButton.filledTonal(
                                icon: const Icon(Icons.add_shopping_cart),
                                tooltip: t.add,
                                onPressed: () => ref.read(cartProvider.notifier).add(item.id),
                              ),
                      ),
                ],
                _ => const <Widget>[],
              },
            ],
          ),
        ),
      ),
    );
  }
}

/// 이 기기에서 넣은 주문의 진행 상태 (서버 모드면 5초마다 갱신)
class _MyOrdersBar extends ConsumerWidget {
  const _MyOrdersBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final mine = ref.watch(myOrdersProvider);
    if (mine.isEmpty) return const SizedBox.shrink();
    final label = {
      OrderStatus.received: t.statusReceived,
      OrderStatus.cooking: t.statusCooking,
      OrderStatus.served: t.statusServed,
    };
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(
          children: [
            Text(t.myOrders, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(width: 8),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final o in mine.take(3))
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Chip(
                          key: Key('my-order-${o.id}'),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(switch (o.status) {
                            OrderStatus.received => Icons.receipt_long,
                            OrderStatus.cooking => Icons.local_fire_department,
                            OrderStatus.served => Icons.check_circle,
                          }, size: 16),
                          label: Text('#${o.shortCode} · ${label[o.status]}'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CartBar extends ConsumerWidget {
  const _CartBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final lang = ref.watch(langProvider);
    final sum = ref.watch(cartTotalProvider);
    if (sum.count == 0) return const SizedBox.shrink();
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.primaryContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              const Icon(Icons.shopping_basket),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  t.cartSummary(sum.count, won(sum.total, lang)),
                  key: const Key('cart-summary'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              FilledButton(
                key: const Key('open-cart'),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  showDragHandle: true,
                  builder: (_) => const _CartSheet(),
                ),
                child: Text(t.orderButton),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CartSheet extends ConsumerWidget {
  const _CartSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final lang = ref.watch(langProvider);
    final cart = ref.watch(cartProvider);
    final menu = ref.watch(menuProvider).value;
    final texts = ref.watch(menuTextsProvider(lang)).value;
    final sum = ref.watch(cartTotalProvider);
    final checkout = ref.watch(checkoutProvider);
    final theme = Theme.of(context);

    if (menu == null || texts == null) return const SizedBox(height: 120);
    final hasSoldOut = cart.keys.any((id) => menu.byId(id)?.isSoldOut ?? false);

    Future<void> submit() async {
      // 시트를 닫아도 결과 안내는 떠야 하므로 화면의 messenger를 먼저 잡아 둔다
      final messenger = ScaffoldMessenger.of(context);
      final navigator = Navigator.of(context);
      final checkout = ref.read(checkoutProvider.notifier);
      final expected = ref.read(cartTotalProvider).total; // 손님이 본 합계
      final order = await checkout.submit();
      if (order != null) {
        if (context.mounted) navigator.pop();
        // 누르기 직전에 사장님이 가격을 바꿨으면 서버(DB) 가격으로 들어간다 → 바뀐 금액을 알려 준다
        final msg = order.total == expected
            ? t.orderPlaced(order.shortCode)
            : t.priceChanged(won(order.total, lang), order.shortCode);
        if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(msg)));
      }
      // 실패는 스낵바 대신 시트 안(주문 버튼 위)에 표시한다 — 열린 시트가 스낵바를 가리기 때문
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.cartTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          if (cart.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(t.cartEmpty)),
            ),
          Flexible(
            child: ListView(
              key: const Key('cart-lines'),
              shrinkWrap: true,
              children: [
                for (final e in cart.entries)
                  if (menu.byId(e.key) case final item?)
                    ListTile(
                      key: Key('cart-line-${item.id}'),
                      contentPadding: EdgeInsets.zero,
                      leading: Text(item.emoji, style: const TextStyle(fontSize: 24)),
                      title: Text(
                        texts.of(item).name,
                        style: item.isSoldOut ? const TextStyle(decoration: TextDecoration.lineThrough) : null,
                      ),
                      subtitle: item.isSoldOut
                          ? Text(t.soldOut, style: TextStyle(color: theme.colorScheme.error))
                          : Text(won(item.price * e.value, lang)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.remove),
                            onPressed: () => ref.read(cartProvider.notifier).remove(item.id),
                          ),
                          Text('${e.value}'),
                          IconButton(
                            icon: const Icon(Icons.add),
                            onPressed: item.isSoldOut ? null : () => ref.read(cartProvider.notifier).add(item.id),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
          ),
          const Divider(),
          Row(
            children: [
              Text(t.total, style: theme.textTheme.titleMedium),
              const Spacer(),
              Text(won(sum.total, lang), style: theme.textTheme.titleLarge),
            ],
          ),
          const SizedBox(height: 12),
          if (checkout.hasError)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                switch (checkout.error) {
                  OrderRejected(reason: 'sold_out', :final itemIds) => t.soldOutItems(
                    itemIds.map((id) => menu.byId(id) == null ? id : texts.of(menu.byId(id)!).name).join(', '),
                  ),
                  _ => t.orderFailed,
                },
                key: const Key('order-error'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (hasSoldOut)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                t.removeSoldOut,
                key: const Key('remove-sold-out'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          FilledButton(
            key: const Key('submit-order'),
            // 주문 중에도 버튼은 눌린다 — 연타는 CheckoutNotifier와 idempotency 키가 막는다.
            // 장바구니에 품절 메뉴가 남아 있으면 먼저 빼게 한다 (보내 봐야 거절된다)
            onPressed: cart.isEmpty || hasSoldOut ? null : submit,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            child: Text(checkout.isLoading ? t.ordering : t.orderButton),
          ),
        ],
      ),
    );
  }
}
