class MenuItem {
  const MenuItem({
    required this.id,
    required this.category,
    required this.name,
    required this.description,
    required this.price,
    required this.tags,
    required this.emoji,
    this.isSoldOut = false,
    this.sourceHash,
  });

  final String id;
  final String category;
  final String name; // 한국어 원문 (주방·주문서에는 항상 이 이름)
  final String description;
  final int price;
  final List<String> tags;
  final String emoji;
  final bool isSoldOut;

  /// 서버 메뉴: 지금 한국어 원문의 해시 (번역을 확인·저장할 때 "이 원문을 보고 했다"는 증거)
  final String? sourceHash;

  factory MenuItem.fromJson(Map<String, dynamic> j) => MenuItem(
    id: j['id'] as String,
    category: j['category'] as String,
    name: j['name'] as String,
    description: j['description'] as String,
    price: j['price'] as int,
    tags: List<String>.from(j['tags'] as List),
    emoji: j['emoji'] as String,
    isSoldOut: j['isSoldOut'] as bool? ?? false,
    sourceHash: j['sourceHash'] as String?,
  );
}

/// 서버 번역의 상태: 사장님이 확인함 / 확인 전(시드·AI) / 한국어가 바뀌어 맞지 않음(손님에게 안 보여 줌)
enum TranslationStatus { reviewed, draft, stale }

class MenuTranslation {
  const MenuTranslation(this.name, this.description, this.status);
  final String name;
  final String description;
  final TranslationStatus status;
}

class Menu {
  const Menu({
    required this.storeName,
    required this.table,
    required this.version,
    required this.categoryIds,
    required this.items,
    this.translations,
  });

  final String storeName;
  final int table;
  final int version;
  final List<String> categoryIds;
  final List<MenuItem> items;

  /// 서버 메뉴일 때만: 언어 → 메뉴 id → 번역 (로컬 데모는 null)
  final Map<String, Map<String, MenuTranslation>>? translations;

  MenuItem? byId(String id) {
    for (final i in items) {
      if (i.id == id) return i;
    }
    return null;
  }

  factory Menu.fromJson(Map<String, dynamic> j) {
    final store = j['store'] as Map<String, dynamic>;
    return Menu(
      storeName: store['name'] as String,
      table: store['table'] as int,
      version: store['version'] as int,
      categoryIds: [for (final c in j['categories'] as List) (c as Map)['id'] as String],
      items: [for (final i in j['items'] as List) MenuItem.fromJson(i as Map<String, dynamic>)],
      translations: switch (j['translations']) {
        final Map<String, dynamic> t => {
          for (final lang in t.entries)
            lang.key: {
              for (final e in (lang.value as Map<String, dynamic>).entries)
                e.key: MenuTranslation(
                  (e.value as Map)['name'] as String,
                  (e.value as Map)['description'] as String? ?? '',
                  TranslationStatus.values.byName((e.value as Map)['status'] as String),
                ),
            },
        },
        _ => null,
      },
    );
  }
}

/// 한 언어로 보여 줄 메뉴 이름·설명. source는 화면에 "AI 번역 / 기본 번역" 표시용.
/// server = 서버 번역(사장님 확인 또는 확인 전 초안)
enum TextSource { original, ai, fallback, server }

class LocalizedText {
  const LocalizedText(this.name, this.description);
  final String name;
  final String description;
}

class MenuTexts {
  const MenuTexts(this.source, this.byId);
  final TextSource source;
  final Map<String, LocalizedText> byId;

  LocalizedText of(MenuItem item) => byId[item.id] ?? LocalizedText(item.name, item.description);
}
