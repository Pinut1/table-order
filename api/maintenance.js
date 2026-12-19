// GET /api/maintenance — Vercel Cron이 하루 한 번 부른다 (vercel.json crons, 한국 시간 새벽 3시).
//  1) 공개 데모에 쌓인 하루 지난 주문을 지운다
//  2) 데모 메뉴(품절·가격·이름·번역)를 처음 상태로 — 공개 데모 사장님 계정으로 누구나 바꿀 수 있으므로
//  3) 그 자체로 DB를 한 번 쓰므로, Supabase 무료 프로젝트가 7일 동안 안 쓰여 일시정지되는 것을 막는다
// Vercel은 CRON_SECRET 환경변수가 있으면 "Authorization: Bearer <CRON_SECRET>"를 붙여 부른다. 그 밖의 호출은 거절.
import { timingSafeEqual } from 'node:crypto';
import { remove, select, DbUnavailable, STORE_ID } from './_lib/supabase.js';
import { resetDemoMenu } from './_lib/demo-menu.js';

export default async function handler(req, res, deps = {}) {
  if (req.method && req.method !== 'GET') return res.status(405).json({ error: 'method_not_allowed' });
  const env = deps.env ?? process.env;
  const secret = env.CRON_SECRET;
  // 길이는 글자 수가 아니라 바이트로 비교해야 한다 (한글 등 여러 바이트 글자가 섞이면 timingSafeEqual이 예외)
  const given = Buffer.from(String(req.headers?.authorization ?? ''));
  const expected = Buffer.from(`Bearer ${secret}`);
  const ok = Boolean(secret) && given.length === expected.length && timingSafeEqual(given, expected);
  if (!ok) return res.status(401).json({ error: 'unauthorized' });
  try {
    const before = new Date(Date.now() - 24 * 3600 * 1000).toISOString();
    await remove(`orders?store_id=eq.${STORE_ID}&created_at=lt.${encodeURIComponent(before)}`, deps);
    await resetDemoMenu(STORE_ID, deps);
    const left = await select(`orders?store_id=eq.${STORE_ID}&select=id`, deps);
    return res.status(200).json({ ok: true, remaining: left?.length ?? 0 });
  } catch (e) {
    console.error('[maintenance]', e.message);
    return res.status(e instanceof DbUnavailable ? 503 : 500).json({ error: 'maintenance_failed' });
  }
}
