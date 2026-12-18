// 공개 데모용 간단한 호출 제한 (키당 1분에 limit회, 키 = "엔드포인트:IP").
// 서버리스 인스턴스마다 따로 세므로 완벽하진 않다 — 실서비스라면 Redis 같은 공용 저장소로 옮긴다.
// Map은 넣은 순서를 기억하므로, 요청이 올 때마다 지웠다 다시 넣어 "가장 최근에 본 키가 맨 뒤"가 되게 한다.
const hits = new Map();
const MAX_TRACKED = 5000;

export function allow(ip, { limit = 10, windowMs = 60_000, now = Date.now() } = {}) {
  const recent = (hits.get(ip) ?? []).filter((t) => now - t < windowMs);
  const allowed = recent.length < limit;
  if (allowed) recent.push(now);
  hits.delete(ip); // 막힌 요청도 "최근에 본 키"로 갱신 — 계속 두드리는 IP가 먼저 지워지지 않게
  hits.set(ip, recent);
  if (hits.size > MAX_TRACKED) prune(now, windowMs);
  return allowed;
}

// 전부 지우면 IP를 바꿔 가며 5천 번 보내는 것만으로 제한이 풀린다 → 오래된 쪽부터 지운다.
// 맨 앞(가장 오래 전에 본 키)부터 만료된 것만 지우다가 만료 안 된 키를 만나면 멈추고,
// 그래도 넘치면 오래된 10%를 한 번에 지운다 (매 요청마다 5천 개를 훑지 않게).
function prune(now, windowMs) {
  for (const [ip, times] of hits) {
    if (now - (times.at(-1) ?? 0) < windowMs) break;
    hits.delete(ip);
  }
  if (hits.size <= MAX_TRACKED) return;
  let drop = Math.ceil(MAX_TRACKED * 0.1);
  for (const ip of hits.keys()) {
    if (drop-- <= 0) break;
    hits.delete(ip);
  }
}

// Vercel이 직접 채우는 헤더를 먼저 믿는다. x-forwarded-for의 첫 값은 클라이언트가 위조할 수 있다.
export function clientIp(req) {
  const h = req.headers ?? {};
  const first = (v) => (Array.isArray(v) ? v[0] : v ?? '').split(',')[0].trim();
  return first(h['x-real-ip']) || first(h['x-vercel-forwarded-for']) || first(h['x-forwarded-for']) || 'unknown';
}

export function trackedCount() {
  return hits.size;
}
