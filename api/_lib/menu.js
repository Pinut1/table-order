import menu from '../../assets/menu.json' with { type: 'json' };

export { menu };

export const LANGS = { en: 'English', vi: 'Vietnamese' };

// LLM에 넘길 메뉴 요약 (가격·태그까지, 설명은 한국어 원문)
export function menuForPrompt(m = menu) {
  return m.items.map(({ id, category, name, description, price, tags }) => ({
    id, category, name, description, price, tags,
  }));
}
