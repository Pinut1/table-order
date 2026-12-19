import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/menu.dart';
import 'order_repository.dart';
import 'owner_auth.dart';

/// 메뉴 저장소. 로컬 데모는 앱에 든 메뉴 파일(수정 불가), 서버 모드는 /api/menu + 메뉴 변경 실시간 알림.
abstract class MenuRepository {
  Future<Menu> load();

  /// 메뉴가 바뀌었다는 신호 (품절·가격 등). 받으면 다시 load 한다.
  Stream<void> changes();

  /// 사장님이 메뉴를 고칠 수 있는지 (서버 모드만)
  bool get canEdit;

  Future<void> update(String id, {int? price, bool? isSoldOut, String? nameKo, String? descriptionKo});

  /// AI 번역 초안 — 저장하지 않는다. 사장님이 확인·수정해서 [saveTranslation]으로 저장.
  Future<Map<String, LocalizedText>> draftTranslation(String id);

  Future<void> saveTranslation(String id, Map<String, LocalizedText> byLang);

  Future<void> resetDemo();
}

class AssetMenuRepository implements MenuRepository {
  @override
  Future<Menu> load() async {
    // cache: false — 테스트마다 새로 읽어야 이전 테스트의 가짜 시계에 묶이지 않는다
    final raw = await rootBundle.loadString('assets/menu.json', cache: false);
    return Menu.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  Stream<void> changes() => const Stream.empty();

  @override
  bool get canEdit => false;

  @override
  Future<void> update(String id, {int? price, bool? isSoldOut, String? nameKo, String? descriptionKo}) =>
      throw UnsupportedError('local menu is read-only');

  @override
  Future<Map<String, LocalizedText>> draftTranslation(String id) => throw UnsupportedError('local menu is read-only');

  @override
  Future<void> saveTranslation(String id, Map<String, LocalizedText> byLang) =>
      throw UnsupportedError('local menu is read-only');

  @override
  Future<void> resetDemo() => throw UnsupportedError('local menu is read-only');
}

class MenuRequestFailed implements Exception {
  const MenuRequestFailed(this.status, this.error);
  final int status;
  final String error;
  @override
  String toString() => 'MenuRequestFailed($status, $error)';
}

class RemoteMenuRepository implements MenuRepository {
  RemoteMenuRepository({required SupabaseClient supabase, http.Client? client, Uri? apiBase, this.storeId = 'hankki'})
    : _sb = supabase,
      _http = client ?? http.Client(),
      _base = apiBase ?? Uri.base;

  final SupabaseClient _sb;
  final http.Client _http;
  final Uri _base;
  final String storeId;
  static const _timeout = Duration(seconds: 20);

  Uri _menu([Map<String, String>? q]) => _base.resolve('/api/menu').replace(queryParameters: q);

  @override
  Future<Menu> load() async {
    final res = await _http.get(_menu()).timeout(_timeout);
    if (res.statusCode != 200) throw MenuRequestFailed(res.statusCode, 'load');
    return Menu.fromJson(_json(res));
  }

  /// 메뉴는 공개 정보라 로그인 없이도 Realtime으로 받는다. 끊기면 잠시 뒤 다시 연결.
  @override
  Stream<void> changes() {
    late final StreamController<void> out;
    StreamSubscription<List<Map<String, dynamic>>>? sub;
    Timer? retry;
    var first = true;
    void connect() {
      sub?.cancel();
      first = true;
      sub = _sb
          .from('menus')
          .stream(primaryKey: ['id'])
          .eq('store_id', storeId)
          .listen(
            (_) {
              if (first) {
                first = false; // 구독 직후 오는 현재 상태는 "변경"이 아니다
                return;
              }
              out.add(null);
            },
            onError: (_) => retry = Timer(const Duration(seconds: 5), connect),
            onDone: () => retry = Timer(const Duration(seconds: 5), connect),
          );
    }

    out = StreamController<void>(
      onListen: connect,
      onCancel: () {
        sub?.cancel();
        retry?.cancel();
      },
    );
    return out.stream;
  }

  @override
  bool get canEdit => true;

  Future<Map<String, dynamic>> _send(String method, Map<String, String> q, [Object? body]) async {
    final req = http.Request(method, _menu(q))
      ..headers.addAll({...await ownerAuthHeader(_sb), 'content-type': 'application/json'});
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await _http.send(req).timeout(_timeout));
    if (res.statusCode == 401) throw const OwnerSessionExpired();
    final json = _json(res);
    if (res.statusCode != 200) throw MenuRequestFailed(res.statusCode, json['error'] as String? ?? 'error');
    return json;
  }

  @override
  Future<void> update(String id, {int? price, bool? isSoldOut, String? nameKo, String? descriptionKo}) => _send(
    'PATCH',
    {'id': id},
    {'price': ?price, 'isSoldOut': ?isSoldOut, 'nameKo': ?nameKo, 'descriptionKo': ?descriptionKo},
  );

  @override
  Future<Map<String, LocalizedText>> draftTranslation(String id) async {
    final json = await _send('POST', {'id': id, 'action': 'translate'});
    final draft = json['draft'] as Map<String, dynamic>;
    return {
      for (final e in draft.entries)
        e.key: LocalizedText((e.value as Map)['name'] as String, (e.value as Map)['description'] as String? ?? ''),
    };
  }

  @override
  Future<void> saveTranslation(String id, Map<String, LocalizedText> byLang) => _send(
    'PUT',
    {'id': id},
    {
      for (final e in byLang.entries) e.key: {'name': e.value.name, 'description': e.value.description},
    },
  );

  @override
  Future<void> resetDemo() => _send('POST', {'action': 'reset-demo'});

  static Map<String, dynamic> _json(http.Response res) {
    try {
      return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }
}
