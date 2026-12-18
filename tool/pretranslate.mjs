// assets/menu_i18n.json(기본 번역)을 LLM(Ollama Cloud 또는 Gemini — api/_lib/llm.js)으로 다시 만든다. 메뉴를 바꾼 뒤 한 번 돌리고, 결과는 사람이 읽어 보고 커밋한다.
// 사용: OLLAMA_API_KEY=... node tool/pretranslate.mjs  (또는 GEMINI_API_KEY)
import { writeFile } from 'node:fs/promises';
import translate from '../api/translate.js';
import { menu, LANGS } from '../api/_lib/menu.js';

const out = {
  _note: 'AI 번역 API를 쓸 수 없을 때 보여 주는 기본 번역. tool/pretranslate.mjs로 다시 만들 수 있습니다.',
  version: menu.store.version,
};
for (const lang of Object.keys(LANGS)) {
  let body;
  const res = { status() { return this; }, setHeader() {}, json(b) { body = b; } };
  await translate({ method: 'GET', query: { lang }, headers: {} }, res);
  if (!body?.items) throw new Error(`${lang}: ${JSON.stringify(body)}`);
  out[lang] = body.items;
  console.log(lang, Object.keys(body.items).length, 'items');
}
await writeFile(new URL('../assets/menu_i18n.json', import.meta.url), JSON.stringify(out, null, 2) + '\n');
