import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../data/menu_repository.dart';
import '../models/menu.dart';
import '../state/providers.dart';
import 'format.dart';
import 'owner_page.dart';

/// 사장님 메뉴 관리: 품절 스위치, 가격·한국어 수정, 번역 상태와 "AI 초안 → 확인 → 저장".
class MenuAdminPage extends ConsumerWidget {
  const MenuAdminPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    if (!ref.watch(menuRepositoryProvider).canEdit) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(t.localMenuReadOnly, textAlign: TextAlign.center),
        ),
      );
    }
    return const OwnerGate(child: _MenuAdminList());
  }
}

/// 메뉴 수정 공통: 성공하면 메뉴를 다시 읽고, 실패하면 알린다 (로그인 만료는 로그인 화면으로)
Future<void> runMenuAction(BuildContext context, WidgetRef ref, Future<void> Function() action) =>
    runOwnerAction(context, ref, () async {
      await action();
      ref.invalidate(menuProvider);
    });

class _MenuAdminList extends ConsumerWidget {
  const _MenuAdminList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context);
    final menu = ref.watch(menuProvider).value;
    if (menu == null) return const Center(child: CircularProgressIndicator());
    final repo = ref.read(menuRepositoryProvider);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(child: Text(t.menuTab, style: Theme.of(context).textTheme.titleLarge)),
            TextButton.icon(
              key: const Key('reset-menu'),
              icon: const Icon(Icons.restore),
              label: Text(t.resetMenu),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    content: Text(t.resetMenuConfirm),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t.cancel)),
                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t.resetMenu)),
                    ],
                  ),
                );
                if (ok == true && context.mounted) await runMenuAction(context, ref, repo.resetDemo);
              },
            ),
          ],
        ),
        Text(t.staleNote, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 8),
        for (final item in menu.items) _MenuRow(item: item, translations: menu.translations ?? const {}),
      ],
    );
  }
}

class _MenuRow extends ConsumerStatefulWidget {
  const _MenuRow({required this.item, required this.translations});
  final MenuItem item;
  final Map<String, Map<String, MenuTranslation>> translations;

  @override
  ConsumerState<_MenuRow> createState() => _MenuRowState();
}

class _MenuRowState extends ConsumerState<_MenuRow> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    await runMenuAction(context, ref, action);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final item = widget.item;
    final repo = ref.read(menuRepositoryProvider);
    final theme = Theme.of(context);
    String statusLabel(String lang) => switch (widget.translations[lang]?[item.id]?.status) {
      TranslationStatus.reviewed => t.translationReviewed,
      TranslationStatus.draft => t.translationDraft,
      TranslationStatus.stale => t.translationStale,
      null => t.translationMissing,
    };
    Color? statusColor(String lang) => switch (widget.translations[lang]?[item.id]?.status) {
      TranslationStatus.reviewed => theme.colorScheme.primaryContainer,
      TranslationStatus.stale || null => theme.colorScheme.errorContainer,
      _ => null,
    };
    return Card(
      key: Key('admin-${item.id}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(item.emoji, style: const TextStyle(fontSize: 28)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.name, style: theme.textTheme.titleMedium),
                      Text(won(item.price, 'ko'), style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
                Text(t.soldOut),
                Switch(
                  key: Key('sold-out-switch-${item.id}'),
                  value: item.isSoldOut,
                  onChanged: _busy ? null : (v) => _run(() => repo.update(item.id, isSoldOut: v)),
                ),
                IconButton(
                  key: Key('edit-${item.id}'),
                  tooltip: t.edit,
                  icon: const Icon(Icons.edit),
                  onPressed: _busy ? null : () => _edit(context),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final lang in ['en', 'vi'])
                  Chip(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: statusColor(lang),
                    label: Text('${lang.toUpperCase()} · ${statusLabel(lang)}'),
                  ),
                TextButton.icon(
                  key: Key('translate-${item.id}'),
                  icon: const Icon(Icons.auto_awesome, size: 18),
                  label: Text(t.aiDraft),
                  onPressed: _busy ? null : () => _translate(context),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final item = widget.item;
    final name = TextEditingController(text: item.name);
    final desc = TextEditingController(text: item.description);
    final price = TextEditingController(text: '${item.price}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${item.emoji} ${item.name}'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                maxLength: 40,
                decoration: InputDecoration(labelText: t.nameKo),
              ),
              TextField(
                controller: desc,
                maxLength: 200,
                maxLines: 3,
                decoration: InputDecoration(labelText: t.descriptionKo),
              ),
              TextField(
                key: const Key('price-field'),
                controller: price,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(7)],
                decoration: InputDecoration(labelText: t.price, suffixText: '원'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t.cancel)),
          FilledButton(key: const Key('save-menu'), onPressed: () => Navigator.pop(ctx, true), child: Text(t.save)),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final newPrice = int.tryParse(price.text);
    await _run(
      () => ref
          .read(menuRepositoryProvider)
          .update(
            item.id,
            nameKo: name.text.trim() == item.name ? null : name.text.trim(),
            descriptionKo: desc.text.trim() == item.description ? null : desc.text.trim(),
            price: newPrice == null || newPrice == item.price ? null : newPrice,
          ),
    );
  }

  /// AI 초안을 받아 사장님이 읽고 고친 뒤 저장 — AI 결과가 바로 손님에게 나가지 않게
  Future<void> _translate(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final item = widget.item;
    final repo = ref.read(menuRepositoryProvider);
    setState(() => _busy = true);
    TranslationDraft? draft;
    await runOwnerAction(context, ref, () async => draft = await repo.draftTranslation(item.id));
    if (mounted) setState(() => _busy = false);
    if (draft == null || !context.mounted) return;
    final fields = {
      for (final lang in ['en', 'vi'])
        lang: (
          TextEditingController(text: draft!.byLang[lang]?.name ?? ''),
          TextEditingController(text: draft!.byLang[lang]?.description ?? ''),
        ),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${item.emoji} ${item.name}'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.translationHint, style: Theme.of(ctx).textTheme.bodySmall),
                for (final e in fields.entries) ...[
                  const SizedBox(height: 12),
                  Text(e.key.toUpperCase(), style: Theme.of(ctx).textTheme.labelLarge),
                  TextField(
                    key: Key('draft-${e.key}-name'),
                    controller: e.value.$1,
                    maxLength: 100,
                    decoration: InputDecoration(labelText: t.nameKo.replaceAll(RegExp(r'\s*\(.*\)'), '')),
                  ),
                  TextField(
                    controller: e.value.$2,
                    maxLength: 300,
                    maxLines: 2,
                    decoration: InputDecoration(labelText: t.descriptionKo.replaceAll(RegExp(r'\s*\(.*\)'), '')),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t.cancel)),
          FilledButton(
            key: const Key('save-translation'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t.reviewAndSave),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final changedMsg = t.sourceChanged;
    await _run(() async {
      try {
        await repo.saveTranslation(item.id, {
          for (final e in fields.entries)
            if (e.value.$1.text.trim().isNotEmpty) e.key: LocalizedText(e.value.$1.text.trim(), e.value.$2.text.trim()),
        }, sourceHash: draft!.sourceHash);
      } on MenuRequestFailed catch (e) {
        // 확인하는 사이 다른 화면에서 한국어가 바뀜 → 옛 원문의 번역을 저장하지 않는다
        if (e.error != 'source_changed') rethrow;
        messenger.showSnackBar(SnackBar(content: Text(changedMsg)));
      }
    });
  }
}
