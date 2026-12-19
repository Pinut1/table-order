import 'package:supabase_flutter/supabase_flutter.dart';

import 'order_repository.dart';

/// 사장님 API 호출용 Authorization 헤더. 노트북이 잠들었다 깨면 토큰이 만료돼 있을 수 있으니 보내기 전에 갱신한다.
/// 갱신도 안 되면(전체 로그아웃 등) OwnerSessionExpired → 화면이 로그인으로 돌려보낸다.
Future<Map<String, String>> ownerAuthHeader(SupabaseClient sb) async {
  var session = sb.auth.currentSession;
  if (session != null && session.isExpired) {
    try {
      session = (await sb.auth.refreshSession()).session;
    } catch (_) {
      throw const OwnerSessionExpired();
    }
  }
  final token = session?.accessToken;
  if (token == null) throw const OwnerSessionExpired();
  return {'authorization': 'Bearer $token'};
}
