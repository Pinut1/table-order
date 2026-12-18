// LLM 응답은 그대로 믿지 않는다: 메뉴에 있는 id만 남기고, 빠진 항목은 실패로 본다.

export function validateTranslation(menu, result) {
  const items = Array.isArray(result?.items) ? result.items : null;
  if (!items) throw new Error('translation: items missing');
  const known = new Set(menu.items.map((i) => i.id));
  const out = {};
  for (const it of items) {
    if (!known.has(it?.id)) continue;
    const name = clean(it.name, 60);
    const description = clean(it.description, 200);
    if (name) out[it.id] = { name, description };
  }
  const missing = [...known].filter((id) => !out[id]);
  if (missing.length) throw new Error(`translation: missing ${missing.join(',')}`);
  return out;
}

export function validateRecommendation(menu, result, max = 3) {
  const known = new Map(menu.items.map((i) => [i.id, i]));
  const seen = new Set();
  const picks = [];
  for (const p of Array.isArray(result?.items) ? result.items : []) {
    if (!known.has(p?.id) || seen.has(p.id)) continue;
    seen.add(p.id);
    picks.push({ id: p.id, reason: clean(p.reason, 120) });
    if (picks.length === max) break;
  }
  return { message: clean(result?.message, 200), items: picks };
}

// AI를 못 쓸 때의 대체 추천: 질문 속 단어를 태그로 바꿔 점수 매기기
const KEYWORDS = {
  spicy: ['매운', '맵', '얼큰', 'spicy', 'hot', ' cay'],
  mild: ['안 매운', '안매운', '안 매워', '안매워', '안 맵', '안맵', '맵지 않', '맵지않', '순한', '담백', 'mild', 'not spicy', 'not hot',
    'no spice', 'không cay', 'ít cay', 'không quá cay'],
  vegetarian: ['채식', '고기 없', '비건', 'vegetarian', 'vegan', 'no meat', 'chay'],
  cold: ['시원', '차가운', '더워', 'cold', 'cool', 'lạnh', 'mát'],
  share: ['같이', '나눠', '안주', 'share', 'sharing', 'chia', 'ăn chung'],
  light: ['가벼운', '가볍', 'light', 'nhẹ'],
  hearty: ['든든', '배고', 'hearty', 'filling', 'hungry', 'no bụng', 'đói'],
  sweet: ['달달', '달콤', '단 ', 'sweet', 'ngọt'],
  beef: ['소고기', 'beef', 'bò'],
  pork: ['돼지', 'pork', 'heo'],
};

const KEYWORD_MESSAGE = {
  ko: '말씀하신 단어로 메뉴를 골라 봤어요.',
  en: 'Here are some dishes that match your words.',
  vi: 'Đây là vài món khớp với yêu cầu của bạn.',
};

export function keywordRecommend(menu, query, lang = 'ko', max = 3) {
  const q = ` ${String(query ?? '').toLowerCase()} `;
  const wanted = Object.entries(KEYWORDS)
    .filter(([, words]) => words.some((w) => q.includes(w)))
    .map(([tag]) => tag);
  // "안 매운"이 "매운"에도 걸리므로 mild가 잡히면 spicy는 뺀다
  const tags = wanted.includes('mild') ? wanted.filter((t) => t !== 'spicy') : wanted;
  const avoidSpicy = wanted.includes('mild');
  const scored = menu.items
    .filter((i) => !(avoidSpicy && i.tags.includes('spicy')))
    .map((i) => ({ i, score: tags.filter((t) => i.tags.includes(t)).length }))
    .filter((s) => s.score > 0)
    .sort((a, b) => b.score - a.score);
  const items = scored.slice(0, max).map(({ i }) => ({ id: i.id, reason: '' }));
  return {
    message: items.length ? KEYWORD_MESSAGE[lang] ?? KEYWORD_MESSAGE.ko : '',
    items,
    matchedTags: tags,
  };
}

function clean(v, maxLen) {
  if (typeof v !== 'string') return '';
  return v.replace(/[\u0000-\u001f]/g, ' ').trim().slice(0, maxLen);
}
