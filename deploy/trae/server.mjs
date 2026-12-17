// kele-audio Web 版生产服务器：静态托管 build/web + 同源反代。
//
// 为什么要服务端：B 站接口/音频/封面都需要特定 UA 与 Referer，且不返回 CORS 头，
// 浏览器直连一定失败；苹果播客接口同理。这里把 tool/dev_proxy.mjs 的能力
// 收成一个可独立部署的进程，静态文件与接口同源，前端代码无需改动。
//
// 路由：
//   /api/*    → https://api.bilibili.com/*   （请求头镜像 x-kele-ua / x-kele-referer / x-kele-cookie）
//   /pp/*     → https://passport.bilibili.com/*（扫码登录）
//   /audio?u= → 音频流式转发，透传 Range
//   /img?u=   → 封面图，补 CORS 与缓存
//   /json?u=  → 苹果播客 JSON，补 CORS
//   /tts/mimo、/tts/doubao → 朗读合成中转（凭据由请求头带入，不落盘不写日志）
//   其余      → public/ 下的静态文件，找不到回落 index.html

import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT || 8080);
const WEB_ROOT = path.resolve(__dirname, 'public');
const API_BASE = 'https://api.bilibili.com';
const PASSPORT_BASE = 'https://passport.bilibili.com';
const DEFAULT_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.otf': 'font/otf',
  '.ttf': 'font/ttf',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.mp3': 'audio/mpeg',
  '.m4a': 'audio/mp4',
  '.txt': 'text/plain; charset=utf-8',
  '.map': 'application/json; charset=utf-8',
};

const HOP_BY_HOP = new Set([
  'connection',
  'keep-alive',
  'transfer-encoding',
  'upgrade',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'set-cookie',
  'content-encoding',
  'content-length',
]);

const pick = (req, key, fallback) => {
  const v = req.headers[key];
  return typeof v === 'string' && v.length > 0 ? v : fallback;
};

async function proxyApi(req, res, url, base = API_BASE, strip = 4) {
  const target = `${base}${url.pathname.slice(strip)}${url.search}`;
  const referer = pick(req, 'x-kele-referer', 'https://www.bilibili.com');
  const headers = {
    'user-agent': pick(req, 'x-kele-ua', DEFAULT_UA),
    referer,
    origin: (() => {
      try {
        return new URL(referer).origin;
      } catch {
        return 'https://www.bilibili.com';
      }
    })(),
    accept: req.headers.accept ?? 'application/json, text/plain, */*',
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
  };
  const cookie = pick(req, 'x-kele-cookie', '');
  if (cookie) headers.cookie = cookie;

  let body;
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    body = await new Promise((resolve) => {
      const chunks = [];
      req.on('data', (c) => chunks.push(c));
      req.on('end', () => resolve(Buffer.concat(chunks)));
    });
    if (req.headers['content-type']) headers['content-type'] = req.headers['content-type'];
  }

  try {
    const upstream = await fetch(target, { method: req.method, headers, body, redirect: 'manual' });
    const buf = Buffer.from(await upstream.arrayBuffer());
    const out = {};
    for (const [k, v] of upstream.headers) {
      if (!HOP_BY_HOP.has(k.toLowerCase())) out[k] = v;
    }
    out['access-control-allow-origin'] = '*';
    res.writeHead(upstream.status, out);
    res.end(buf);
  } catch (err) {
    res.writeHead(502, { 'content-type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify({ code: -1, message: `proxy: ${err.message}` }));
  }
}

function streamUpstream(target, options) {
  return target.startsWith('https:') ? https.request(target, options) : http.request(target, options);
}

function proxyAudio(req, res, url) {
  let target = '';
  try {
    target = decodeURIComponent(url.searchParams.get('u') || '');
  } catch {
    target = '';
  }
  if (!/^https?:\/\//.test(target)) {
    res.writeHead(400, { 'content-type': 'text/plain; charset=utf-8' });
    res.end('缺少或非法的 u 参数（应为完整音频 URL）');
    return;
  }
  const referer = url.searchParams.get('ref') || 'https://www.bilibili.com';
  const headers = {
    'user-agent': url.searchParams.get('ua') || DEFAULT_UA,
    referer,
    origin: (() => {
      try {
        return new URL(referer).origin;
      } catch {
        return 'https://www.bilibili.com';
      }
    })(),
    accept: '*/*',
    'accept-encoding': 'identity',
  };
  if (req.headers.range) headers.range = req.headers.range;

  const upstream = streamUpstream(target, { method: 'GET', headers });
  upstream.on('response', (up) => {
    const out = {};
    for (const [k, v] of Object.entries(up.headers)) {
      if (!HOP_BY_HOP.has(k.toLowerCase())) out[k] = v;
    }
    out['access-control-allow-origin'] = '*';
    // 同 tool/dev_proxy.mjs：音频是原样流式透传，剥掉 content-length 会退化成
    // chunked，浏览器媒体元素拿不到总长度 → seekable 恒为空 → 拖进度无效。
    const lenKey = Object.keys(up.headers).find(
      (k) => k.toLowerCase() === 'content-length',
    );
    if (lenKey) out['content-length'] = up.headers[lenKey];
    res.writeHead(up.statusCode || 502, out);
    up.pipe(res);
  });
  upstream.on('error', (err) => {
    if (!res.headersSent) res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
    res.end(`proxy/audio: ${err.message}`);
  });
  upstream.end();
}

async function proxySimple(req, res, url, contentType, cache) {
  let target = '';
  try {
    target = decodeURIComponent(url.searchParams.get('u') || '');
  } catch {
    target = '';
  }
  if (!/^https?:\/\//.test(target)) {
    res.writeHead(400, { 'content-type': 'text/plain; charset=utf-8' });
    res.end('缺少或非法的 u 参数（应为完整 URL）');
    return;
  }
  try {
    const upstream = await fetch(target, {
      headers: {
        'user-agent': DEFAULT_UA,
        referer: 'https://www.bilibili.com',
        accept: contentType.startsWith('image') ? 'image/avif,image/webp,image/*,*/*;q=0.8' : 'application/json',
      },
      redirect: 'follow',
    });
    const buf = Buffer.from(await upstream.arrayBuffer());
    res.writeHead(upstream.status, {
      'content-type': upstream.headers.get('content-type') || contentType,
      'access-control-allow-origin': '*',
      'cache-control': cache,
    });
    res.end(buf);
  } catch (err) {
    if (!res.headersSent) res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
    res.end(`proxy: ${err.message}`);
  }
}

function serveStatic(req, res, url) {
  if (!fs.existsSync(WEB_ROOT)) {
    res.writeHead(500, { 'content-type': 'text/plain; charset=utf-8' });
    res.end(`public 目录不存在：${WEB_ROOT}`);
    return;
  }
  let rel = decodeURIComponent(url.pathname);
  if (rel.endsWith('/')) rel += 'index.html';
  let file = path.join(WEB_ROOT, rel);
  if (!file.startsWith(WEB_ROOT)) {
    res.writeHead(403).end('forbidden');
    return;
  }
  if (!fs.existsSync(file) || fs.statSync(file).isDirectory()) {
    file = path.join(WEB_ROOT, 'index.html');
  }
  const type = MIME[path.extname(file).toLowerCase()] ?? 'application/octet-stream';
  res.writeHead(200, { 'content-type': type, 'cache-control': 'no-cache' });
  fs.createReadStream(file).pipe(res);
}

http
  .createServer((req, res) => {
    const url = new URL(req.url, `http://localhost:${PORT}`);
    if (req.method === 'OPTIONS') {
      res.writeHead(204, {
        'access-control-allow-origin': '*',
        'access-control-allow-headers': '*',
        'access-control-allow-methods': 'GET,POST,HEAD,OPTIONS',
      });
      res.end();
      return;
    }
    if (url.pathname === '/api' || url.pathname.startsWith('/api/')) {
      void proxyApi(req, res, url, API_BASE, 4);
    } else if (url.pathname === '/pp' || url.pathname.startsWith('/pp/')) {
      void proxyApi(req, res, url, PASSPORT_BASE, 3);
    } else if (url.pathname === '/audio') {
      proxyAudio(req, res, url);
    } else if (url.pathname === '/img') {
      void proxySimple(req, res, url, 'image/jpeg', 'public, max-age=604800');
    } else if (url.pathname === '/json') {
      void proxySimple(req, res, url, 'application/json; charset=utf-8', 'public, max-age=300');
    } else if (url.pathname === '/__health') {
      res.writeHead(200, { 'content-type': 'text/plain' }).end('ok');
    } else {
      serveStatic(req, res, url);
    }
  })
  .listen(PORT, () => {
    console.log(`kele-audio web on :${PORT} (root=${WEB_ROOT})`);
  });