// 주문 REST API
//  POST   /api/orders                  손님 주문 { table, idempotencyKey, items: [{ itemId, qty }] }
//  GET    /api/orders?id=..&token=..   손님이 자기 주문 상태 확인 (주문할 때 받은 token 필요)
//  PATCH  /api/orders?id=..            사장님: 상태 한 단계 앞으로 { from } (Authorization: Bearer <로그인 토큰>)
//  DELETE /api/orders                  사장님: 데모 주문 비우기
// 가격·품절·중복은 DB 함수(create_order)가 판단한다. 여기서는 입력 모양과 권한만 확인한다.
import { createHash } from 'node:crypto';
import { rpc, select, remove, userFromJwt, ownerStore, DbUnavailable, STORE_ID } from './_lib/supabase.js';
import { allow, clientIp } from './_lib/ratelimit.js';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const KEY = /^[A-Za-z0-9-]{8,100}$/;

export default async function handler(req, res, deps = {}) {
  try {
    switch (req.method) {
      case 'POST': return await placeOrder(req, res, deps);
      case 'GET': return await orderStatus(req, res, deps);
      case 'PATCH': return await advance(req, res, deps);
      case 'DELETE': return await clearDemo(req, res, deps);
      default: return res.status(405).json({ error: 'method_not_allowed' });
    }
  } catch (e) {
    console.error('[orders]', e.message);
    return res.status(e instanceof DbUnavailable ? 503 : 500).json({ error: 'db_unavailable' });
  }
}

// 같은 품목이 여러 줄로 와도 합치고, id 순으로 정렬한 "id:qty" 목록 — 같은 장바구니면 항상 같은 값
export function normalizeItems(items) {
  if (!Array.isArray(items) || items.length === 0 || items.length > 30) return null;
  const merged = new Map();
  for (const it of items) {
    const id = it?.itemId;
    const qty = it?.qty;
    if (typeof id !== 'string' || !/^[a-z0-9-]{1,40}$/.test(id)) return null;
    if (!Number.isInteger(qty) || qty < 1 || qty > 50) return null;
    merged.set(id, (merged.get(id) ?? 0) + qty);
  }
  for (const qty of merged.values()) if (qty > 50) return null;
  return [...merged].sort(([a], [b]) => a.localeCompare(b)).map(([id, qty]) => ({ id, qty }));
}

export const payloadHash = (table, items) =>
  createHash('sha256').update(`${table}|${items.map((i) => `${i.id}:${i.qty}`).join(',')}`).digest('hex');

async function placeOrder(req, res, deps) {
  if (!allow(`orders:${clientIp(req)}`, { limit: 20 })) return res.status(429).json({ error: 'rate_limited' });
  const body = req.body ?? {};
  const table = body.table;
  if (!Number.isInteger(table) || table < 1 || table > 99) return res.status(400).json({ error: 'invalid_table' });
  if (typeof body.idempotencyKey !== 'string' || !KEY.test(body.idempotencyKey)) {
    return res.status(400).json({ error: 'invalid_key' });
  }
  const items = normalizeItems(body.items);
  if (!items) return res.status(400).json({ error: 'invalid_items' });

  const result = await rpc('create_order', {
    p_store_id: STORE_ID,
    p_table_no: table,
    p_idempotency_key: body.idempotencyKey,
    p_payload_hash: payloadHash(table, items),
    p_items: items,
  }, deps);

  if (result?.error) {
    const status = { sold_out: 409, conflict: 409, unknown_item: 400, empty: 400 }[result.error] ?? 400;
    return res.status(status).json({ error: result.error, itemIds: result.item_ids ?? [] });
  }
  return res.status(result.status === 'created' ? 201 : 200).json({
    order: toClient(result.order),
    orderToken: result.order_token,
    duplicate: result.status === 'existing',
  });
}

async function orderStatus(req, res, deps) {
  if (!allow(`order-status:${clientIp(req)}`, { limit: 60 })) return res.status(429).json({ error: 'rate_limited' });
  const { id, token } = req.query ?? {};
  if (typeof id !== 'string' || !UUID.test(id) || typeof token !== 'string' || !UUID.test(token)) {
    return res.status(400).json({ error: 'invalid_query' });
  }
  const rows = await select(
    `orders?id=eq.${id}&order_token=eq.${token}` +
      '&select=id,table_no,status,total,created_at,items:order_items(menu_id,name_ko,unit_price,qty)',
    deps,
  );
  if (!rows?.length) return res.status(404).json({ error: 'not_found' }); // id나 token이 틀리면 있는지조차 알려 주지 않는다
  res.setHeader('Cache-Control', 'no-store');
  return res.status(200).json({ order: toClient(rows[0]) });
}

async function requireOwner(req, deps) {
  const auth = req.headers?.authorization ?? '';
  const jwt = auth.startsWith('Bearer ') ? auth.slice(7) : '';
  const user = await userFromJwt(jwt, deps);
  if (!user?.id) return null;
  return ownerStore(user.id, deps);
}

async function advance(req, res, deps) {
  const store = await requireOwner(req, deps);
  if (!store) return res.status(401).json({ error: 'owner_only' });
  const id = req.query?.id;
  const from = req.body?.from;
  if (typeof id !== 'string' || !UUID.test(id)) return res.status(400).json({ error: 'invalid_id' });
  if (!['received', 'cooking'].includes(from)) return res.status(400).json({ error: 'invalid_transition' });
  const rows = await select(`orders?id=eq.${id}&store_id=eq.${encodeURIComponent(store)}&select=id`, deps);
  if (!rows?.length) return res.status(404).json({ error: 'not_found' }); // 다른 매장 주문은 없는 것처럼
  const result = await rpc('advance_order', { p_order_id: id, p_from: from }, deps);
  if (result?.error) return res.status(409).json({ error: result.error }); // stale = 다른 화면에서 먼저 바꿈
  return res.status(200).json({ order: toClient(result.order) });
}

async function clearDemo(req, res, deps) {
  const store = await requireOwner(req, deps);
  if (!store) return res.status(401).json({ error: 'owner_only' });
  await remove(`orders?store_id=eq.${encodeURIComponent(store)}`, deps);
  return res.status(204).end();
}

export function toClient(o) {
  return {
    id: o.id,
    table: o.table_no,
    status: o.status,
    total: o.total,
    createdAt: o.created_at,
    lines: (o.items ?? []).map((i) => ({ itemId: i.menu_id, nameKo: i.name_ko, unitPrice: i.unit_price, qty: i.qty })),
  };
}
