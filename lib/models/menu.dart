class MenuItem {
  const MenuItem({
    required this.id,
    required this.category,
    required this.name,
    required this.description,
    required this.price,
    required this.tags,
    required this.emoji,
  });

  final String id;
  final String category;
  final String name; // 한국어 원문 (주방·주문서에는 항상 이 이름)
  final String description;
  final int price;
  final List<String> tags;
  final String emoji;

  factory MenuItem.fromJson(Map<String, dynamic> j) => MenuItem(
        id: j['id'] as String,
        category: j['category'] as String,
        name: j['name'] as String,
        description: j['description'] as String,
        price: j['price'] as int,
        tags: List<String>.from(j['tags'] as List),
        emoji: j['emoji'] as String,
      );
}

class Menu {
  const Menu({
    required this.storeName,
    required this.table,
    required this.version,
    required this.categoryIds,
    required this.items,
  });

  final String storeName;
  final int table;
  final int version;
  final List<String> categoryIds;
  final List<MenuItem> items;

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
    );
  }
}

/// 한 언어로 보여 줄 메뉴 이름·설명. source는 화면에 "AI 번역 / 기본 번역" 표시용.
enum TextSource { original, ai, fallback }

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
