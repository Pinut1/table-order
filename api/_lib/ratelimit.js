// 공개 데모용 간단한 호출 제한 (IP당 1분에 limit회).
// 서버리스 인스턴스마다 따로 세므로 완벽하진 않다 — 실서비스라면 Redis 같은 공용 저장소로 옮긴다.
const hits = new Map();
const MAX_TRACKED = 5000;

export function allow(ip, { limit = 10, windowMs = 60_000, now = Date.now() } = {}) {
  const recent = (hits.get(ip) ?? []).filter((t) => now - t < windowMs);
  if (recent.length >= limit) {
    hits.set(ip, recent);
    return false;
  }
  recent.push(now);
  hits.delete(ip); // 다시 넣어서 Map 순서 = 최근 사용 순
  hits.set(ip, recent);
  if (hits.size > MAX_TRACKED) prune(now, windowMs);
  return true;
}

// 전부 지우면 IP를 바꿔 가며 5천 번 보내는 것만으로 제한이 풀린다 → 만료된 것부터, 그래도 많으면 오래된 것부터 지운다
function prune(now, windowMs) {
  for (const [ip, times] of hits) {
    if (times.every((t) => now - t >= windowMs)) hits.delete(ip);
  }
  for (const ip of hits.keys()) {
    if (hits.size <= MAX_TRACKED) break;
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
