// Ollama Cloud (https://ollama.com/api/chat) 호출.
// 클라우드 모델은 structured output(format)을 지원하지 않아서, 스키마를 프롬프트에 넣고
// 돌아온 글에서 JSON을 꺼낸 뒤 서버에서 다시 검증한다 (validate.js).
import { AiUnavailable } from './gemini.js';

const ENDPOINT = 'https://ollama.com/api/chat';

export async function generateJson({ system, prompt, schema, fetchImpl = fetch, env = process.env }) {
  const key = env.OLLAMA_API_KEY;
  if (!key) throw new AiUnavailable('OLLAMA_API_KEY not set');
  const model = env.OLLAMA_MODEL || 'deepseek-v4.1-flash';

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 25_000);
  try {
    const res = await fetchImpl(ENDPOINT, {
      method: 'POST',
      signal: ctrl.signal,
      headers: { 'content-type': 'application/json', authorization: `Bearer ${key}` },
      body: JSON.stringify({
        model,
        stream: false,
        options: { temperature: 0.3 },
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

// ```json 펜스나 앞뒤 설명이 붙어 와도 첫 { 부터 마지막 } 까지를 JSON으로 읽는다
export function extractJson(text) {
  if (typeof text !== 'string') throw new AiUnavailable('ollama: empty response');
  const start = text.indexOf('{');
  const end = text.lastIndexOf('}');
  if (start < 0 || end <= start) throw new AiUnavailable('ollama: no JSON in response');
  try {
    return JSON.parse(text.slice(start, end + 1));
  } catch {
    throw new AiUnavailable('ollama: invalid JSON');
  }
}
