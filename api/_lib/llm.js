// LLM 공급자 선택: LLM_PROVIDER=ollama|gemini. 지정이 없으면 키가 있는 쪽을 쓴다.
// 공급자가 바뀌어도 호출하는 쪽(translate/recommend)과 응답 검증은 그대로다.
import * as gemini from './gemini.js';
import * as ollama from './ollama.js';

const PROVIDERS = { gemini, ollama };

export function pickProvider(env = process.env) {
  if (PROVIDERS[env.LLM_PROVIDER]) return env.LLM_PROVIDER;
  if (env.OLLAMA_API_KEY) return 'ollama';
  return 'gemini';
}

export function generateJson(args) {
  const env = args.env ?? process.env;
  return PROVIDERS[pickProvider(env)].generateJson({ ...args, env });
}

export { AiUnavailable } from './gemini.js';
