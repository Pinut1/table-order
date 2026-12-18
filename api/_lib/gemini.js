// Gemini REST 호출 — 키는 서버 환경변수에만 둔다 (브라우저로 나가지 않음)
const ENDPOINT = 'https://generativelanguage.googleapis.com/v1beta/models';

export class AiUnavailable extends Error {}

export async function generateJson({ system, prompt, schema, fetchImpl = fetch, env = process.env }) {
  const key = env.GEMINI_API_KEY;
  if (!key) throw new AiUnavailable('GEMINI_API_KEY not set');
  const model = env.GEMINI_MODEL || 'gemini-2.5-flash';

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 20_000);
  try {
    const res = await fetchImpl(`${ENDPOINT}/${model}:generateContent`, {
      method: 'POST',
      signal: ctrl.signal,
      headers: { 'content-type': 'application/json', 'x-goog-api-key': key },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: system }] },
        contents: [{ role: 'user', parts: [{ text: prompt }] }],
        generationConfig: {
          temperature: 0.3,
          responseMimeType: 'application/json',
          responseSchema: schema,
        },
      }),
    });
    if (!res.ok) throw new AiUnavailable(`gemini ${res.status}`);
    const data = await res.json();
    const text = data?.candidates?.[0]?.content?.parts?.map((p) => p.text ?? '').join('');
    if (!text) throw new AiUnavailable('gemini: empty response');
    return JSON.parse(text);
  } catch (e) {
    if (e instanceof AiUnavailable) throw e;
    throw new AiUnavailable(`gemini: ${e.name === 'AbortError' ? 'timeout' : e.message}`);
  } finally {
    clearTimeout(timer);
  }
}
