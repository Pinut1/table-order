// 로컬 확인용: build/web 정적 파일 + /api/* 를 Vercel 함수처럼 실행 (배포에는 쓰지 않음)
// 사용: node dev-server.mjs [port]   (OLLAMA_API_KEY/GEMINI_API_KEY가 없으면 번역은 기본 번역, 추천은 키워드 추천)
import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize, sep } from 'node:path';

const port = Number(process.argv[2] ?? 8790);
const root = join(import.meta.dirname, 'build', 'web');
const types = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json',
  '.wasm': 'application/wasm', '.png': 'image/png', '.ico': 'image/x-icon', '.otf': 'font/otf', '.ttf': 'font/ttf' };

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  if (url.pathname.startsWith('/api/')) {
    const name = url.pathname.slice(5).replace(/[^a-z-]/g, '');
    let mod;
    try { mod = await import(`./api/${name}.js`); } catch { res.writeHead(404).end(); return; }
    let body = '';
    for await (const chunk of req) body += chunk;
    let parsed;
    try { parsed = body ? JSON.parse(body) : undefined; } catch { res.writeHead(400).end('invalid json'); return; }
    const vreq = { method: req.method, headers: req.headers, query: Object.fromEntries(url.searchParams), body: parsed };
    const vres = {
      status(c) { res.statusCode = c; return this; },
      setHeader(k, v) { res.setHeader(k, v); },
      json(b) { res.setHeader('content-type', 'application/json; charset=utf-8'); res.end(JSON.stringify(b)); },
      end() { res.end(); },
    };
    await mod.default(vreq, vres);
    return;
  }
  const file = normalize(join(root, url.pathname === '/' ? 'index.html' : url.pathname));
  if (file !== root && !file.startsWith(root + sep)) { res.writeHead(403).end(); return; }
  try {
    const data = await readFile(file);
    res.writeHead(200, { 'content-type': types[extname(file)] ?? 'application/octet-stream' }).end(data);
  } catch {
    res.writeHead(200, { 'content-type': 'text/html' }).end(await readFile(join(root, 'index.html')));
  }
}).listen(port, () => console.log(`http://localhost:${port}`));
