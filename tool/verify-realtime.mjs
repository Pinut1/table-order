// 사장님(로그인)은 새 주문을 Realtime으로 받고, 로그인 안 한 구독자는 못 받는지 확인한다. 회원가입이 막혀 있는지도 본다.
import { randomUUID } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';
import orders from '../api/orders.js';
import demoLogin from '../api/demo-login.js';

const { SUPABASE_URL, SUPABASE_ANON_KEY } = process.env;
let failed = 0;
const check = (name, ok, extra = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${extra ? `  (${extra})` : ''}`); if (!ok) failed++; };
const call = async (handler, req) => {
  const out = {};
  const res = { status(c) { out.status = c; return this; }, json(b) { out.body = b; return this; }, end() { return this; }, setHeader() {} };
  await handler({ headers: { 'x-real-ip': '203.0.113.9', ...(req.headers ?? {}) }, ...req, headers: { 'x-real-ip': '203.0.113.9', ...(req.headers ?? {}) } }, res);
  return out;
};

const signup = await fetch(`${SUPABASE_URL}/auth/v1/signup`, {
  method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, 'content-type': 'application/json' },
  body: JSON.stringify({ email: `bot-${Date.now()}@example.com`, password: 'Passw0rd!Passw0rd' }),
});
check('회원가입이 막혀 있다', !signup.ok, `status ${signup.status}`);

const login = await call(demoLogin, { method: 'POST' });
const owner = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false } });
await owner.auth.setSession({ access_token: login.body.access_token, refresh_token: login.body.refresh_token });
const anon = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, { auth: { persistSession: false } });

const got = { owner: [], anon: [] };
const sub = (client, who) => new Promise((resolve) => {
  client.channel(`orders-${who}`)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'orders' }, (p) => got[who].push(p))
    .subscribe((s) => { if (s === 'SUBSCRIBED') resolve(); });
});
await Promise.all([sub(owner, 'owner'), sub(anon, 'anon')]);
await new Promise((r) => setTimeout(r, 1500));

const t0 = Date.now();
const placed = await call(orders, { method: 'POST', body: { table: 4, idempotencyKey: randomUUID(), items: [{ itemId: 'tteokbokki', qty: 1 }] } });
for (let i = 0; i < 50 && got.owner.length === 0; i++) await new Promise((r) => setTimeout(r, 100));
check('사장님은 새 주문을 Realtime으로 받는다', got.owner.some((p) => p.new?.id === placed.body.order.id), `${Date.now() - t0}ms`);
check('Realtime 메시지에 order_token이 없다', got.owner.every((p) => !('order_token' in (p.new ?? {}))));
await new Promise((r) => setTimeout(r, 1500));
// anon에는 orders 읽기 권한 자체가 없어서(REST 401), Realtime은 "INSERT가 있었다"는 빈 알림 + 401 오류만 보낸다.
// 주문 내용(테이블·메뉴·금액)은 한 글자도 오지 않는 것을 확인한다.
check('로그인 안 한 구독자에게는 주문 내용이 전혀 오지 않는다',
  got.anon.every((p) => Object.keys(p.new ?? {}).length === 0 && JSON.stringify(p.errors ?? []).includes('401')),
  got.anon.map((p) => `${p.eventType} keys=${Object.keys(p.new ?? {}).length}`).join(', ') || '0건');

await call(orders, { method: 'DELETE', headers: { authorization: `Bearer ${login.body.access_token}` } });
await owner.removeAllChannels(); await anon.removeAllChannels();
console.log(failed ? `\n${failed} FAILED` : '\nALL PASSED');
process.exit(failed ? 1 : 0);
