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
