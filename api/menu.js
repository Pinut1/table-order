// 메뉴 REST API
//  GET   /api/menu                         손님·사장님: 메뉴 + 번역(상태 포함) + menu_version
//  PATCH /api/menu?id=..                   사장님: { price?, isSoldOut?, nameKo?, descriptionKo? }
//  POST  /api/menu?id=..&action=translate  사장님: 이 메뉴의 영어·베트남어 번역 "초안"을 AI로 (저장하지 않음)
//  PUT   /api/menu?id=..                   사장님: 확인한 번역 저장 { en: { name, description }, vi: {...} }
//  POST  /api/menu?action=reset-demo       사장님: 데모 메뉴를 처음 상태로 (공개 데모라 누가 바꿔 놓을 수 있다)
// 사장님 확인은 orders.js와 같은 방식(JWT → owners). 쓰기는 service role로, 항상 store_id로 범위를 묶는다.
import { select, patch as patchRows, upsert, userFromJwt, ownerStore, DbUnavailable } from './_lib/supabase.js';
import { loadMenu, sourceHash } from './_lib/menudb.js';
import { generateJson, AiUnavailable } from './_lib/llm.js';
import { allow, clientIp } from './_lib/ratelimit.js';
import { resetDemoMenu } from './_lib/demo-menu.js';

const ID = /^[a-z0-9-]{1,40}$/;

export default async function handler(req, res, deps = {}) {
  res.setHeader('Cache-Control', 'no-store'); // 품절은 바로 보여야 한다
  try {
    if (req.method === 'GET') {
      if (!allow(`menu:${clientIp(req)}`, { limit: 120 })) return res.status(429).json({ error: 'rate_limited' });
      return res.status(200).json(await loadMenu(deps));
    }
    const store = await requireOwner(req, deps);
    if (!store) return res.status(401).json({ error: 'owner_only' });
    if (!allow(`menu-write:${clientIp(req)}`, { limit: 30 })) return res.status(429).json({ error: 'rate_limited' });
    const action = req.query?.action;
    if (req.method === 'POST' && action === 'reset-demo') {
      await resetDemoMenu(store, deps);
      return res.status(200).json(await loadMenu(deps));
    }
    const id = req.query?.id;
    if (typeof id !== 'string' || !ID.test(id)) return res.status(400).json({ error: 'invalid_id' });
    if (req.method === 'PATCH') return await updateMenu(store, id, req.body ?? {}, res, deps);
    if (req.method === 'POST' && action === 'translate') return await draftTranslation(store, id, req, res, deps);
    if (req.method === 'PUT') return await saveTranslation(store, id, req.body ?? {}, res, deps);
    return res.status(405).json({ error: 'method_not_allowed' });
  } catch (e) {
    console.error('[menu]', e.message);
    if (e instanceof DbUnavailable) return res.status(503).json({ error: 'db_unavailable' });
    if (e instanceof SyntaxError) return res.status(400).json({ error: 'invalid_json' });
    return res.status(500).json({ error: 'server_error' });
  }
}

async function requireOwner(req, deps) {
  const auth = req.headers?.authorization ?? '';
  const jwt = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
  const user = await userFromJwt(jwt, deps);
  return user?.id ? ownerStore(user.id, deps) : null;
}

const text = (v, max) => (typeof v === 'string' && v.trim().length >= 1 && v.length <= max ? v.trim() : null);

async function updateMenu(store, id, body, res, deps) {
  const patch = {};
  if ('price' in body) {
    if (!Number.isInteger(body.price) || body.price < 0 || body.price > 1_000_000) return res.status(400).json({ error: 'invalid_price' });
    patch.price = body.price;
  }
  if ('isSoldOut' in body) {
    if (typeof body.isSoldOut !== 'boolean') return res.status(400).json({ error: 'invalid_sold_out' });
    patch.is_sold_out = body.isSoldOut;
  }
  if ('nameKo' in body) {
    const v = text(body.nameKo, 40);
    if (!v) return res.status(400).json({ error: 'invalid_name' });
    patch.name_ko = v;
  }
  if ('descriptionKo' in body) {
    if (typeof body.descriptionKo !== 'string' || body.descriptionKo.length > 200) return res.status(400).json({ error: 'invalid_description' });
    patch.description_ko = body.descriptionKo.trim();
  }
  if (Object.keys(patch).length === 0) return res.status(400).json({ error: 'nothing_to_update' });
  const rows = await patchRows(`menus?id=eq.${id}&store_id=eq.${encodeURIComponent(store)}`, patch, deps);
  if (!rows?.length) return res.status(404).json({ error: 'not_found' });
  return res.status(200).json(await loadMenu(deps));
}

const DRAFT_SCHEMA = {
  type: 'OBJECT',
  properties: {
    en: { type: 'OBJECT', properties: { name: { type: 'STRING' }, description: { type: 'STRING' } }, required: ['name', 'description'] },
    vi: { type: 'OBJECT', properties: { name: { type: 'STRING' }, description: { type: 'STRING' } }, required: ['name', 'description'] },
  },
  required: ['en', 'vi'],
};

async function draftTranslation(store, id, req, res, deps) {
  if (!allow(`menu-translate:${clientIp(req)}`, { limit: 10 })) return res.status(429).json({ error: 'rate_limited' });
  const rows = await select(`menus?id=eq.${id}&store_id=eq.${encodeURIComponent(store)}&select=name_ko,description_ko`, deps);
  const m = rows?.[0];
  if (!m) return res.status(404).json({ error: 'not_found' });
  try {
    const raw = await generateJson({
      system: 'Translate one Korean restaurant menu item into English and Vietnamese for foreign customers. ' +
        'Name: a natural dish name (keep well-known Korean names like Bibimbap). Description: short, mention spiciness and main ' +
        'ingredients. Never add prices, allergens or claims that are not in the source.',
      prompt: JSON.stringify({ name: m.name_ko, description: m.description_ko }),
      schema: DRAFT_SCHEMA,
      ...deps,
    });
    const draft = {};
    for (const lang of ['en', 'vi']) {
      const name = text(raw?.[lang]?.name, 100);
      if (!name) throw new AiUnavailable(`draft: ${lang} name missing`);
      draft[lang] = { name, description: typeof raw[lang].description === 'string' ? raw[lang].description.trim().slice(0, 300) : '' };
    }
    return res.status(200).json({ draft }); // 저장하지 않는다 — 사장님이 확인하고 PUT으로 저장
  } catch (e) {
    console.error('[menu draft]', e.message);
    return res.status(503).json({ error: 'ai_unavailable' });
  }
}

async function saveTranslation(store, id, body, res, deps) {
  const rows = await select(`menus?id=eq.${id}&store_id=eq.${encodeURIComponent(store)}&select=name_ko,description_ko`, deps);
  const m = rows?.[0];
  if (!m) return res.status(404).json({ error: 'not_found' });
  const hash = sourceHash(m.name_ko, m.description_ko);
  const upserts = [];
  for (const lang of ['en', 'vi']) {
    if (!(lang in body)) continue;
    const name = text(body[lang]?.name, 100);
    const description = body[lang]?.description ?? '';
    if (!name || typeof description !== 'string' || description.length > 300) return res.status(400).json({ error: `invalid_${lang}` });
    upserts.push({ menu_id: id, lang, name, description: description.trim(), source: 'owner', source_hash: hash,
      reviewed_at: new Date().toISOString(), updated_at: new Date().toISOString() });
  }
  if (!upserts.length) return res.status(400).json({ error: 'nothing_to_save' });
  await upsert('menu_translations', upserts, deps);
  return res.status(200).json(await loadMenu(deps));
}
