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
  if (!res.ok) throw new DbUnavailable(`supabase ${method} ${path.split('?')[0]} → ${res.status}`);
  return res.status === 204 ? null : res.json();
}

export const rpc = (fn, args, deps) => call(`/rest/v1/rpc/${fn}`, { method: 'POST', body: args, ...deps });

export const select = (pathWithQuery, deps) => call(`/rest/v1/${pathWithQuery}`, deps);

export const remove = (pathWithQuery, deps) =>
  call(`/rest/v1/${pathWithQuery}`, { method: 'DELETE', headers: { prefer: 'return=minimal' }, ...deps });

/// 사장님 로그인 토큰(JWT) → 사용자. 위조·만료 토큰이면 null.
export async function userFromJwt(jwt, { env = process.env, fetchImpl = fetch } = {}) {
  if (!jwt) return null;
  const { url, key } = config(env);
  try {
    const res = await fetchImpl(`${url}/auth/v1/user`, {
      headers: { apikey: key, authorization: `Bearer ${jwt}` },
      signal: AbortSignal.timeout(10_000),
    });
    return res.ok ? await res.json() : null;
  } catch {
    return null;
  }
}

/// 이 사용자가 사장님으로 등록된 매장 id (없으면 null)
export async function ownerStore(userId, deps) {
  const rows = await select(`owners?user_id=eq.${encodeURIComponent(userId)}&select=store_id`, deps);
  return rows?.[0]?.store_id ?? null;
}
