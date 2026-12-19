// POST /api/demo-login → 데모 사장님 세션 { access_token, refresh_token, expires_in }
// 데모 계정 비밀번호를 앱 번들에 넣지 않으려고 서버가 대신 로그인한다.
// (비밀번호를 모르면 로그인한 사람도 비밀번호를 바꿀 수 없다 — Supabase "Secure password change" 설정과 함께)
import { allow, clientIp } from './_lib/ratelimit.js';

export default async function handler(req, res, { env = process.env, fetchImpl = fetch } = {}) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'method_not_allowed' });
  if (!allow(`demo-login:${clientIp(req)}`, { limit: 5 })) return res.status(429).json({ error: 'rate_limited' });
  const url = env.SUPABASE_URL?.replace(/\/$/, '');
  const apikey = env.SUPABASE_ANON_KEY;
  const email = env.DEMO_OWNER_EMAIL;
  const password = env.DEMO_OWNER_PASSWORD;
  if (!url || !apikey || !email || !password) return res.status(503).json({ error: 'demo_unavailable' });
  try {
    // 공개 데모 계정이라 누구나 로그인해 자기 user_metadata를 마음대로 바꿀 수 있다.
    // 큰 값을 넣으면 그 뒤 발급되는 모든 토큰이 커져 사이트가 망가지므로, 로그인 때마다 비운다.
    if (env.SUPABASE_SERVICE_ROLE_KEY) await resetDemoMetadata(url, env, fetchImpl, email);
    const r = await fetchImpl(`${url}/auth/v1/token?grant_type=password`, {
      method: 'POST',
      headers: { apikey, 'content-type': 'application/json' },
      body: JSON.stringify({ email, password }),
      signal: AbortSignal.timeout(10_000),
    });
    if (!r.ok) {
      console.error('[demo-login] supabase', r.status);
      return res.status(503).json({ error: 'demo_unavailable' });
    }
    const s = await r.json();
    res.setHeader('Cache-Control', 'no-store');
    return res.status(200).json({ access_token: s.access_token, refresh_token: s.refresh_token, expires_in: s.expires_in });
  } catch (e) {
    console.error('[demo-login]', e.message);
    return res.status(503).json({ error: 'demo_unavailable' });
  }
}

async function resetDemoMetadata(url, env, fetchImpl, email) {
  const headers = { apikey: env.SUPABASE_SERVICE_ROLE_KEY, authorization: `Bearer ${env.SUPABASE_SERVICE_ROLE_KEY}`,
    'content-type': 'application/json' };
  const list = await fetchImpl(`${url}/auth/v1/admin/users?per_page=50`, { headers, signal: AbortSignal.timeout(10_000) });
  if (!list.ok) return;
  const user = (await list.json()).users?.find((u) => u.email === email);
  if (!user) return;
  const meta = user.user_metadata ?? {};
  if (Object.keys(meta).length === 0 || (Object.keys(meta).length === 1 && meta.email_verified !== undefined)) return;
  await fetchImpl(`${url}/auth/v1/admin/users/${user.id}`, {
    method: 'PUT', headers, body: JSON.stringify({ user_metadata: {} }), signal: AbortSignal.timeout(10_000),
  });
}
