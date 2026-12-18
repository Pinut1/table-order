import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/menu.dart';

class Recommendation {
  const Recommendation({required this.fromAi, required this.message, required this.picks});
  final bool fromAi; // false면 서버가 키워드 추천으로 내려간 것
  final String message;
  final List<({String id, String reason})> picks;
}

class RateLimited implements Exception {}

/// Vercel 함수(/api/*)를 부른다. Gemini 키는 서버에만 있고 앱에는 없다.
class AiApi {
  AiApi({http.Client? client, Uri? base})
      : _client = client ?? http.Client(),
        _base = base ?? _defaultBase();

  final http.Client _client;
  final Uri _base;

  static Uri _defaultBase() {
    const fromEnv = String.fromEnvironment('API_BASE');
    return fromEnv.isNotEmpty ? Uri.parse(fromEnv) : Uri.base;
  }

  /// 실패하면 null — 화면은 앱에 들어 있는 기본 번역을 쓴다.
  Future<Map<String, LocalizedText>?> translate(String lang) async {
    try {
      final res = await _client
          .get(_base.resolve('/api/translate?lang=$lang'))
          .timeout(const Duration(seconds: 25));
      if (res.statusCode != 200) return null;
      final items = (jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>)['items'] as Map<String, dynamic>;
      return {
        for (final e in items.entries)
          e.key: LocalizedText((e.value as Map)['name'] as String, (e.value as Map)['description'] as String? ?? ''),
      };
    } catch (_) {
      return null;
    }
  }

  Future<Recommendation> recommend(String query, String lang) async {
    final res = await _client
        .post(
          _base.resolve('/api/recommend'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'query': query, 'lang': lang}),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode == 429) throw RateLimited();
    if (res.statusCode != 200) throw Exception('recommend ${res.statusCode}');
    final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    return Recommendation(
      fromAi: j['source'] == 'ai',
      message: j['message'] as String? ?? '',
      picks: [
        for (final p in j['items'] as List)
          (id: (p as Map)['id'] as String, reason: p['reason'] as String? ?? ''),
      ],
    );
  }
}
