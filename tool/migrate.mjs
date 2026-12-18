// supabase/migrations/*.sql 을 이름 순서대로, 아직 안 한 것만 적용한다 (한 파일 = 한 트랜잭션).
// 사용: SUPABASE_DB_URL=postgresql://... node tool/migrate.mjs
import { readdir, readFile } from 'node:fs/promises';
import pg from 'pg';

const url = process.env.SUPABASE_DB_URL;
if (!url) throw new Error('SUPABASE_DB_URL not set');
const dir = new URL('../supabase/migrations/', import.meta.url);
const client = new pg.Client({ connectionString: url, ssl: { rejectUnauthorized: false } });
await client.connect();
try {
  await client.query(`create table if not exists public.schema_migrations (
    name text primary key, applied_at timestamptz not null default now())`);
  await client.query('revoke all on public.schema_migrations from public, anon, authenticated');
  const done = new Set((await client.query('select name from public.schema_migrations')).rows.map((r) => r.name));
  const files = (await readdir(dir)).filter((f) => f.endsWith('.sql')).sort();
  for (const f of files) {
    if (done.has(f)) continue;
    const sql = await readFile(new URL(f, dir), 'utf8');
    await client.query('begin');
    try {
      await client.query(sql);
      await client.query('insert into public.schema_migrations (name) values ($1)', [f]);
      await client.query('commit');
      console.log('applied', f);
    } catch (e) {
      await client.query('rollback');
      throw new Error(`${f}: ${e.message}`);
    }
  }
  console.log('migrations up to date');
} finally {
  await client.end();
}
