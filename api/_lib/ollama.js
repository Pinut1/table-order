// Ollama Cloud (https://ollama.com/api/chat) 호출.
// 클라우드 모델은 structured output(format)을 지원하지 않아서, 스키마를 프롬프트에 넣고
// 돌아온 글에서 JSON을 꺼낸 뒤 서버에서 다시 검증한다 (validate.js).
import { AiUnavailable, LLM_TIMEOUT_MS, MAX_OUTPUT_TOKENS } from './gemini.js';

const ENDPOINT = 'https://ollama.com/api/chat';

export async function generateJson({ system, prompt, schema, fetchImpl = fetch, env = process.env }) {
  const key = env.OLLAMA_API_KEY;
  if (!key) throw new AiUnavailable('OLLAMA_API_KEY not set');
  const model = env.OLLAMA_MODEL || 'deepseek-v4.1-flash';

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), LLM_TIMEOUT_MS);
  try {
    const res = await fetchImpl(ENDPOINT, {
      method: 'POST',
      signal: ctrl.signal,
      headers: { 'content-type': 'application/json', authorization: `Bearer ${key}` },
      body: JSON.stringify({
        model,
        stream: false,
        options: { temperature: 0.3, num_predict: MAX_OUTPUT_TOKENS },
        messages: [
          {
            role: 'system',
            content: `${system}\nReply with a single JSON object only, no markdown, matching this JSON schema:\n${JSON.stringify(schema)}`,
          },
          { role: 'user', content: prompt },
        ],
      }),
    });
    if (!res.ok) throw new AiUnavailable(`ollama ${res.status}`);
    const data = await res.json();
    return extractJson(data?.message?.content);
  } catch (e) {
    if (e instanceof AiUnavailable) throw e;
    throw new AiUnavailable(`ollama: ${e.name === 'AbortError' ? 'timeout' : e.message}`);
  } finally {
    clearTimeout(timer);
  }
}

// 답이 JSON 그대로 오지 않을 때: 통째로 → ```json 블록 → 중괄호 짝이 맞는 첫 객체 순서로 시도한다.
// (설명문에 { } 가 섞여 있어도 문자열 안의 괄호는 세지 않는다)
export function extractJson(text) {
  if (typeof text !== 'string' || !text.trim()) throw new AiUnavailable('ollama: empty response');
  const candidates = [text.trim()];
  const fence = text.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fence) candidates.push(fence[1].trim());
  for (let i = text.indexOf('{'); i >= 0; i = text.indexOf('{', i + 1)) {
    const end = matchBrace(text, i);
    if (end > 0) candidates.push(text.slice(i, end + 1));
  }
  for (const c of candidates) {
    try {
      const v = JSON.parse(c);
      if (v && typeof v === 'object' && !Array.isArray(v)) return v;
    } catch { /* 다음 후보 */ }
  }
  throw new AiUnavailable('ollama: no JSON object in response');
}

function matchBrace(s, start) {
  let depth = 0, inStr = false, esc = false;
  for (let i = start; i < s.length; i++) {
    const ch = s[i];
    if (inStr) {
      if (esc) esc = false;
      else if (ch === '\\') esc = true;
      else if (ch === '"') inStr = false;
    } else if (ch === '"') inStr = true;
    else if (ch === '{') depth++;
    else if (ch === '}' && --depth === 0) return i;
  }
  return -1;
}
