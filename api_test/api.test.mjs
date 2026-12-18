import { test } from 'node:test';
import assert from 'node:assert/strict';
import translate from '../api/translate.js';
import recommend from '../api/recommend.js';
import { menu } from '../api/_lib/menu.js';
import { validateRecommendation, keywordRecommend } from '../api/_lib/validate.js';
import { allow } from '../api/_lib/ratelimit.js';

function mockRes() {
  return {
    statusCode: 0, headers: {}, body: undefined,
    status(c) { this.statusCode = c; return this; },
    json(b) { this.body = b; return this; },
    setHeader(k, v) { this.headers[k] = v; },
  };
}
const geminiReturning = (obj, status = 200) => async () => ({
  ok: status === 200, status,
  json: async () => ({ candidates: [{ content: { parts: [{ text: JSON.stringify(obj) }] } }] }),
});
const env = { GEMINI_API_KEY: 'test' };
let ipSeq = 0;
const req = (extra) => ({ headers: { 'x-forwarded-for': `10.0.0.${++ipSeq}` }, ...extra });

test('recommend: 메뉴에 없는 id와 중복은 버리고 최대 3개', () => {
  const r = validateRecommendation(menu, {
    message: 'ok',
    items: [{ id: 'pizza', reason: 'x' }, { id: 'bibimbap', reason: 'a' }, { id: 'bibimbap', reason: 'b' },
      { id: 'bulgogi' }, { id: 'sikhye' }, { id: 'cola' }],
  });
  assert.deepEqual(r.items.map((i) => i.id), ['bibimbap', 'bulgogi', 'sikhye']);
});

test('keyword: "안 매운"이면 매운 메뉴는 빠진다', () => {
  const r = keywordRecommend(menu, '안 매운 걸로 든든하게');
  assert.ok(r.items.length > 0);
  for (const { id } of r.items) assert.ok(!menu.items.find((i) => i.id === id).tags.includes('spicy'));
});

test('keyword: 베트남어 "chay"는 채식 메뉴', () => {
  const r = keywordRecommend(menu, 'món chay');
  assert.ok(r.items.some((i) => i.id === 'bibimbap'));
});

test('recommend API: AI 응답을 검증해서 돌려준다', async () => {
  const res = mockRes();
  await recommend(req({ method: 'POST', body: { query: '매운 거', lang: 'ko' } }), res, {
    env, fetchImpl: geminiReturning({ message: '추천해요', items: [{ id: 'jeyuk', reason: '매콤해요' }, { id: 'hack' }] }),
  });
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.source, 'ai');
  assert.deepEqual(res.body.items, [{ id: 'jeyuk', reason: '매콤해요' }]);
});

test('recommend API: 키가 없거나 AI가 실패하면 키워드 추천으로', async () => {
  for (const deps of [{ env: {} }, { env, fetchImpl: geminiReturning({}, 500) }]) {
    const res = mockRes();
    await recommend(req({ method: 'POST', body: { query: 'something spicy', lang: 'en' } }), res, deps);
    assert.equal(res.body.source, 'keyword');
    assert.ok(res.body.items.length > 0);
  }
});

test('recommend API: 빈 질문 400, GET 405', async () => {
  const a = mockRes(); await recommend(req({ method: 'POST', body: { query: '  ' } }), a, { env });
  assert.equal(a.statusCode, 400);
  const b = mockRes(); await recommend(req({ method: 'GET' }), b, { env });
  assert.equal(b.statusCode, 405);
});

test('translate API: 항목이 빠진 번역은 502로 실패 처리 (앱은 기본 번역 사용)', async () => {
  const res = mockRes();
  await translate(req({ query: { lang: 'en' } }), res, {
    env, fetchImpl: geminiReturning({ items: [{ id: 'bibimbap', name: 'Bibimbap', description: 'rice' }] }),
  });
  assert.equal(res.statusCode, 502);
});

test('translate API: 전체 번역이면 200 + CDN 캐시 헤더', async () => {
  const items = menu.items.map((i) => ({ id: i.id, name: `EN ${i.id}`, description: 'desc' }));
  const res = mockRes();
  await translate(req({ query: { lang: 'vi' } }), res, { env, fetchImpl: geminiReturning({ items }) });
  assert.equal(res.statusCode, 200);
  assert.equal(Object.keys(res.body.items).length, menu.items.length);
  assert.match(res.headers['Cache-Control'], /s-maxage/);
});

test('translate API: 지원하지 않는 언어 400', async () => {
  const res = mockRes();
  await translate(req({ query: { lang: 'fr' } }), res, { env });
  assert.equal(res.statusCode, 400);
});

test('rate limit: 1분에 limit회까지만', () => {
  const now = 1_000_000;
  for (let i = 0; i < 3; i++) assert.ok(allow('1.2.3.4', { limit: 3, now }));
  assert.equal(allow('1.2.3.4', { limit: 3, now }), false);
  assert.ok(allow('1.2.3.4', { limit: 3, now: now + 61_000 }));
});

test('provider: OLLAMA_API_KEY가 있으면 ollama, LLM_PROVIDER가 우선', async () => {
  const { pickProvider } = await import('../api/_lib/llm.js');
  assert.equal(pickProvider({ OLLAMA_API_KEY: 'k' }), 'ollama');
  assert.equal(pickProvider({ OLLAMA_API_KEY: 'k', LLM_PROVIDER: 'gemini' }), 'gemini');
  assert.equal(pickProvider({}), 'gemini');
});

test('ollama: 마크다운 펜스가 붙은 JSON도 읽고, 응답 위치는 message.content', async () => {
  let sent;
  const fetchImpl = async (url, init) => {
    sent = { url, init };
    return { ok: true, status: 200, json: async () => ({ message: { content: '```json\n{"message":"맛있어요","items":[{"id":"bibimbap","reason":"채식"}]}\n```' } }) };
  };
  const res = mockRes();
  await recommend(req({ method: 'POST', body: { query: '채식', lang: 'ko' } }), res, { env: { OLLAMA_API_KEY: 'k' }, fetchImpl });
  assert.equal(sent.url, 'https://ollama.com/api/chat');
  assert.equal(sent.init.headers.authorization, 'Bearer k');
  assert.equal(JSON.parse(sent.init.body).stream, false);
  assert.equal(res.body.source, 'ai');
  assert.deepEqual(res.body.items, [{ id: 'bibimbap', reason: '채식' }]);
});

test('ollama: JSON이 아닌 답이면 키워드 추천으로', async () => {
  const fetchImpl = async () => ({ ok: true, status: 200, json: async () => ({ message: { content: '죄송해요, 잘 모르겠어요' } }) });
  const res = mockRes();
  await recommend(req({ method: 'POST', body: { query: 'spicy', lang: 'en' } }), res, { env: { OLLAMA_API_KEY: 'k' }, fetchImpl });
  assert.equal(res.body.source, 'keyword');
});
