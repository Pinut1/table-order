// 공개 데모용 간단한 호출 제한 (IP당 1분에 limit회).
// 서버리스 인스턴스마다 따로 세므로 완벽하진 않다 — 실서비스라면 Redis 같은 공용 저장소로 옮긴다.
const hits = new Map();

export function allow(ip, { limit = 10, windowMs = 60_000, now = Date.now() } = {}) {
  const recent = (hits.get(ip) ?? []).filter((t) => now - t < windowMs);
  if (recent.length >= limit) {
    hits.set(ip, recent);
    return false;
  }
  recent.push(now);
  hits.set(ip, recent);
  if (hits.size > 5000) hits.clear();
  return true;
}

export function clientIp(req) {
  const fwd = req.headers['x-forwarded-for'];
  return (Array.isArray(fwd) ? fwd[0] : fwd ?? '').split(',')[0].trim() || 'unknown';
}
