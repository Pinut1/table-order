// GET /api/translate?lang=en|vi → { lang, version, source: 'ai', items: { [id]: { name, description } } }
// 메뉴가 바뀌지 않는 한 결과가 같으므로 CDN에 하루 캐시한다.
import { menu, menuForPrompt, LANGS } from './_lib/menu.js';
import { generateJson, AiUnavailable } from './_lib/gemini.js';
import { validateTranslation } from './_lib/validate.js';
import { allow, clientIp } from './_lib/ratelimit.js';

const SCHEMA = {
  type: 'OBJECT',
  properties: {
    items: {
      type: 'ARRAY',
      items: {
        type: 'OBJECT',
        properties: { id: { type: 'STRING' }, name: { type: 'STRING' }, description: { type: 'STRING' } },
        required: ['id', 'name', 'description'],
      },
    },
  },
  required: ['items'],
};

export function buildTranslatePrompt(lang) {
  return {
    system:
      `You translate a Korean restaurant menu into ${LANGS[lang]} for foreign customers ordering at a table tablet. ` +
      'Keep each "id" unchanged. Names: natural dish names a local would understand; keep a well-known Korean name ' +
      '(e.g. Bibimbap, Tteokbokki) when it is commonly used. Descriptions: short, mention spiciness and main ingredients. ' +
      'Never add prices, allergens or claims that are not in the source.',
    prompt: JSON.stringify(menuForPrompt().map(({ id, name, description }) => ({ id, name, description }))),
  };
}

export default async function handler(req, res, deps = {}) {
  const lang = String(req.query?.lang ?? '');
  if (!LANGS[lang]) return res.status(400).json({ error: 'unsupported_lang' });
  if (!allow(clientIp(req), { limit: 20 })) return res.status(429).json({ error: 'rate_limited' });

  try {
    const raw = await generateJson({ ...buildTranslatePrompt(lang), schema: SCHEMA, ...deps });
    const items = validateTranslation(menu, raw);
    res.setHeader('Cache-Control', 'public, s-maxage=86400, stale-while-revalidate=604800');
    return res.status(200).json({ lang, version: menu.store.version, source: 'ai', items });
  } catch (e) {
    console.error('[translate]', e.message);
    const status = e instanceof AiUnavailable ? 503 : 502;
    return res.status(status).json({ error: 'ai_unavailable' });
  }
}
