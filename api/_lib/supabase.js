// Supabase를 라이브러리 없이 HTTP(PostgREST·Auth)로 부른다.
// service role 키는 RLS를 건너뛰므로 서버(Vercel 함수)에만 둔다 — 앱에는 공개용 anon 키만.
export class DbUnavailable extends Error {}

export const STORE_ID = 'hankki';

function config(env) {
  const url = env.SUPABASE_URL?.replace(/\/$/, '');
  const key = env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) throw new DbUnavailable('SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY not set');
  return { url, key };
}

async function call(path, { method = 'GET', body, headers = {}, env = process.env, fetchImpl = fetch } = {}) {
  const { url, key } = config(env);
  let res;
  try {
    res = await fetchImpl(`${url}${path}`, {
      method,
      headers: { apikey: key, authorization: `Bearer ${key}`, 'content-type': 'application/json', ...headers },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(10_000),
    });
  } catch (e) {
    throw new DbUnavailable(`supabase: ${e.message}`);
  }
  if (!res.ok) {
    const detail = (await res.text().catch(() => '')).slice(0, 200);
    throw new DbUnavailable(`supabase ${method} ${path.split('?')[0]} → ${res.status} ${detail}`);
  }
  if (res.status === 204) return null;
  try {
    const body = await res.text(); // return=minimal이면 201이어도 본문이 비어 있다
    return body ? JSON.parse(body) : null;
  } catch {
    throw new DbUnavailable(`supabase ${method} ${path.split('?')[0]} → invalid JSON`);
  }
}

export const rpc = (fn, args, deps) => call(`/rest/v1/rpc/${fn}`, { method: 'POST', body: args, ...deps });

export const select = (pathWithQuery, deps) => call(`/rest/v1/${pathWithQuery}`, deps);

/// 조건에 맞는 행을 고치고 고친 행들을 돌려준다 (없으면 [])
export const patch = (pathWithQuery, body, deps) =>
  call(`/rest/v1/${pathWithQuery}`, { method: 'PATCH', body, headers: { prefer: 'return=representation' }, ...deps });

/// 기본 키가 같으면 덮어쓰고, 없으면 넣는다
export const upsert = (table, rows, deps) =>
  call(`/rest/v1/${table}`, { method: 'POST', body: rows, headers: { prefer: 'resolution=merge-duplicates,return=minimal' }, ...deps });

export const remove = (pathWithQuery, deps) =>
  call(`/rest/v1/${pathWithQuery}`, { method: 'DELETE', headers: { prefer: 'return=minimal' }, ...deps });

/// 사장님 로그인 토큰(JWT) → 사용자. 위조·만료 토큰이면 null.
/// Supabase Auth가 죽었거나 응답이 없으면 "로그인 안 됨"(401)이 아니라 장애(503)로 구분한다.
export async function userFromJwt(jwt, { env = process.env, fetchImpl = fetch } = {}) {
  if (!jwt) return null;
  const { url, key } = config(env);
  let res;
  try {
    res = await fetchImpl(`${url}/auth/v1/user`, {
      // 사용자 토큰 확인에는 공개 anon 키면 충분하다 (service role 키를 필요 이상으로 보내지 않음)
      headers: { apikey: env.SUPABASE_ANON_KEY || key, authorization: `Bearer ${jwt}` },
      signal: AbortSignal.timeout(10_000),
    });
  } catch (e) {
    throw new DbUnavailable(`auth: ${e.message}`);
  }
  if (res.status === 401 || res.status === 403) return null;
  if (!res.ok) throw new DbUnavailable(`auth → ${res.status}`);
  return res.json();
}

/// 이 사용자가 사장님으로 등록된 매장 id (없으면 null)
export async function ownerStore(userId, deps) {
  const rows = await select(`owners?user_id=eq.${encodeURIComponent(userId)}&select=store_id`, deps);
  return rows?.[0]?.store_id ?? null;
}
