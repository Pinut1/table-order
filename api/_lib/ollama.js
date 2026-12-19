// Ollama Cloud (https://ollama.com/api/chat) 호출.
// 클라우드 모델은 structured output(format)을 지원하지 않아서, 스키마를 프롬프트에 넣고
// 돌아온 글에서 JSON을 꺼낸 뒤 서버에서 다시 검증한다 (validate.js).
import { AiUnavailable, LLM_TIMEOUT_MS, MAX_OUTPUT_TOKENS } from './gemini.js';

const ENDPOINT = 'https://ollama.com/api/chat';

export async function generateJson({ system, prompt, schema, maxOutputTokens = MAX_OUTPUT_TOKENS, fetchImpl = fetch, env = process.env }) {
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
        // 생각(reasoning) 모델은 생각 토큰도 출력 한도를 쓴다 — 번역·추천엔 필요 없으니 꺼서 답(JSON)이 비거나 잘리지 않게
        think: false,
        options: { temperature: 0.3, num_predict: maxOutputTokens },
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

// 답이 JSON 그대로 오지 않을 때: 통째로 → ```json 블록들 → 중괄호 짝이 맞는 객체들 순서로 시도한다.
// 대부분은 첫 단계에서 끝나므로 뒤 단계는 필요할 때만 계산한다.
// 객체가 여러 개면 가장 긴 것을 답으로 본다 (설명문 속 작은 예시 {"id":"x"}보다 실제 답이 길다).
export function extractJson(text) {
  if (typeof text !== 'string' || !text.trim()) throw new AiUnavailable('ollama: empty response');
  const whole = parseObject(text.trim());
  if (whole) return whole;
  for (const m of text.matchAll(/```(?:json)?\s*([\s\S]*?)```/gi)) {
    const v = parseObject(m[1].trim());
    if (v) return v;
  }
  let best = null, bestLen = 0;
  for (let i = text.indexOf('{'); i >= 0; i = text.indexOf('{', i + 1)) {
    const end = matchBrace(text, i);
    if (end < 0 || end - i + 1 <= bestLen) continue;
    const v = parseObject(text.slice(i, end + 1));
    if (v) { best = v; bestLen = end - i + 1; }
  }
  if (best) return best;
  throw new AiUnavailable('ollama: no JSON object in response');
}

function parseObject(s) {
  try {
    const v = JSON.parse(s);
    return v && typeof v === 'object' && !Array.isArray(v) ? v : null;
  } catch {
    return null;
  }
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
