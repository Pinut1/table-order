// Gemini REST 호출 — 키는 서버 환경변수에만 둔다 (브라우저로 나가지 않음)
const ENDPOINT = 'https://generativelanguage.googleapis.com/v1beta/models';

// 서버가 LLM을 기다리는 시간은 앱(AiApi, 20초)보다 짧아야 한다.
// 그래야 LLM이 느릴 때 서버가 먼저 포기하고 대체 응답(키워드 추천)을 앱에 돌려줄 수 있다.
export const LLM_TIMEOUT_MS = 15_000;
export const MAX_OUTPUT_TOKENS = 2048;

export class AiUnavailable extends Error {}

export async function generateJson({ system, prompt, schema, maxOutputTokens = MAX_OUTPUT_TOKENS, fetchImpl = fetch, env = process.env }) {
  const key = env.GEMINI_API_KEY;
  if (!key) throw new AiUnavailable('GEMINI_API_KEY not set');
  const model = env.GEMINI_MODEL || 'gemini-2.5-flash';

  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), LLM_TIMEOUT_MS);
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
          maxOutputTokens,
          // 2.5 계열은 생각(thinking) 토큰도 출력 한도에 포함된다 — 번역·추천에는 필요 없으니 꺼서 JSON이 잘리지 않게
          thinkingConfig: { thinkingBudget: 0 },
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
