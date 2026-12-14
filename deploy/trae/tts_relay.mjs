// kele-audio Web 端 TTS 同源中转。
//
// 浏览器拿不到的东西（豆包握手要放 Cookie 头、跨域抓不到 CORS）在这里补上：
//   POST /tts/mimo    { text, voice }         header x-kele-tts-cred: <MiMo API Key>
//   POST /tts/doubao  { text, voice, rate, pitch } header x-kele-tts-cred: <豆包 Cookie>
// 两者都直接回 audio/wav 字节。
//
// 凭据只在本请求内存里活着：不落盘、不写日志、不做任何缓存。
// 每个 IP 每分钟 20 次，单次文本 ≤ 400 字，防止站点被当成免费 TTS 接口刷。

import https from 'node:https';
import crypto from 'node:crypto';

const MAX_BODY_BYTES = 16 * 1024;
const MAX_CHARS = 400;
const WINDOW_MS = 60_000;
const MAX_PER_WINDOW = 20;
const MIMO_TIMEOUT_MS = 35_000;
const DOUBAO_TIMEOUT_MS = 35_000;

const buckets = new Map();

function rateLimitOk(ip) {
  const now = Date.now();
  const bucket = buckets.get(ip);
  if (!bucket || now - bucket.start > WINDOW_MS) {
    buckets.set(ip, { start: now, count: 1 });
    return true;
  }
  bucket.count += 1;
  return bucket.count <= MAX_PER_WINDOW;
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > MAX_BODY_BYTES) {
        reject(new Error('请求体过大'));
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

function json(res, status, payload) {
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
  });
  res.end(JSON.stringify(payload));
}

function audio(res, bytes) {
  res.writeHead(200, {
    'content-type': 'audio/wav',
    'content-length': bytes.length,
    'cache-control': 'no-store',
  });
  res.end(bytes);
}

// ---------------------------------------------------------------- MiMo

async function synthesizeMimo(apiKey, text, voice) {
  const body = JSON.stringify({
    model: 'mimo-v2.5-tts',
    messages: [
      {
        role: 'user',
        content:
          '请用自然、清晰、有感情的中文朗读下面的文本，保持原文的停顿与语气，' +
          '不要增删内容，不要读出提示词。',
      },
      { role: 'assistant', content: text },
    ],
    audio: { format: 'wav', voice: voice || 'mimo_default' },
    stream: false,
  });
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), MIMO_TIMEOUT_MS);
  try {
    const upstream = await fetch('https://api.xiaomimimo.com/v1/chat/completions', {
      method: 'POST',
      headers: {
        authorization: `Bearer ${apiKey}`,
        'content-type': 'application/json',
      },
      body,
      signal: controller.signal,
    });
    const raw = await upstream.text();
    if (!upstream.ok) {
      const error = new Error(String(upstream.status));
      error.status = upstream.status;
      error.detail = raw.slice(0, 300);
      throw error;
    }
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw new Error('MiMo 返回内容无法解析');
    }
    const first = parsed?.choices?.[0];
    const encoded =
      first?.message?.audio?.data ?? first?.audio?.data ?? null;
    if (typeof encoded !== 'string' || encoded.length === 0) {
      throw new Error('MiMo 未返回朗读音频');
    }
    const base64 = encoded.replace(/^data:.*;base64,/, '');
    const bytes = Buffer.from(base64, 'base64');
    if (bytes.length === 0) throw new Error('MiMo 返回空音频');
    return bytes;
  } finally {
    clearTimeout(timer);
  }
}

// -------------------------------------------------------------- 豆包 WS

/**
 * 极简 WebSocket 客户端：只做握手 + 文本/二进制帧收发（不协商压缩）。
 * 之所以不用 Node 内置 WebSocket：它无法自定义 Cookie 等握手头，而豆包的
 * 登录态就是放在 Cookie 里的。
 */
function openWs({ host, port = 443, path: wsPath, headers, timeoutMs }) {
  return new Promise((resolve, reject) => {
    let settled = false;
    const fail = (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    };
    const req = https.request({ host, port, path: wsPath, method: 'GET', headers });
    req.setTimeout(timeoutMs, () => fail(new Error('豆包连接超时')));
    req.on('error', (err) => fail(err));
    req.on('response', (res) => {
      // 非 101：风控/限流/登录失效，服务端会回 JSON 说明。
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const text = Buffer.concat(chunks).toString('utf8');
        const err = new Error(`豆包握手被拒（HTTP ${res.statusCode}）`);
        err.status = res.statusCode;
        err.detail = text.slice(0, 200);
        fail(err);
      });
    });
    req.on('upgrade', (res, socket, head) => {
      if (settled) return;
      settled = true;
      resolve(makeSocket(socket, head));
    });
    req.end();
  });
}

/** 组装豆包握手（参数与 Android 端 DoubaoTtsClient 保持一致）。 */
function openDoubaoWs({ cookie, speaker, rate, pitch, timeoutMs }) {
  const deviceId = randomId19();
  const webId = randomId19();
  const params = {
    speaker,
    format: 'wav',
    speech_rate: String(rate),
    pitch: String(pitch),
    version_code: '20800',
    language: 'zh',
    device_platform: 'web',
    aid: '497858',
    real_aid: '497858',
    pkg_type: 'release_version',
    device_id: deviceId,
    pc_version: '2.46.3',
    web_id: webId,
    tea_uid: webId,
    region: '',
    sys_region: '',
    samantha_web: '1',
    'use-olympus-account': '1',
    web_tab_id: uuid4(),
  };
  const query = Object.entries(params)
    .map(([k, v]) => `${k}=${encodeURIComponent(v)}`)
    .join('&');
  const wsKey = crypto.randomBytes(16).toString('base64');
  const headers = {
    host: 'ws-samantha.doubao.com',
    upgrade: 'websocket',
    connection: 'Upgrade',
    'sec-websocket-key': wsKey,
    'sec-websocket-version': '13',
    cookie,
    origin: 'https://www.doubao.com',
    'user-agent':
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 ' +
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'cache-control': 'no-cache',
    pragma: 'no-cache',
  };

  return openWs({
    host: 'ws-samantha.doubao.com',
    port: 443,
    path: `/samantha/audio/tts?${query}`,
    headers,
    timeoutMs,
  });
}

function makeSocket(socket, head) {
  const listeners = { message: null, close: null };
  let buffer = head && head.length ? Buffer.from(head) : Buffer.alloc(0);
  let fragments = [];
  let fragmentsOpcode = 0;

  const emitMessage = (opcode, payload) => {
    if (opcode === 0x1) listeners.message?.(payload.toString('utf8'), false);
    else if (opcode === 0x2) listeners.message?.(payload, true);
  };

  socket.on('data', (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 2) {
      const first = buffer[0];
      const second = buffer[1];
      const fin = (first & 0x80) !== 0;
      const opcode = first & 0x0f;
      const masked = (second & 0x80) !== 0;
      let length = second & 0x7f;
      let offset = 2;
      if (length === 126) {
        if (buffer.length < offset + 2) return;
        length = buffer.readUInt16BE(offset);
        offset += 2;
      } else if (length === 127) {
        if (buffer.length < offset + 8) return;
        const big = buffer.readBigUInt64BE(offset);
        length = Number(big);
        offset += 8;
      }
      let mask = null;
      if (masked) {
        if (buffer.length < offset + 4) return;
        mask = buffer.subarray(offset, offset + 4);
        offset += 4;
      }
      if (buffer.length < offset + length) return;
      let payload = buffer.subarray(offset, offset + length);
      buffer = buffer.subarray(offset + length);
      if (mask) {
        payload = Buffer.from(payload);
        for (let i = 0; i < payload.length; i++) payload[i] ^= mask[i % 4];
      }
      if (opcode === 0x8) {
        listeners.close?.();
        socket.destroy();
        return;
      }
      if (opcode === 0x9) {
        sendFrame(socket, 0xa, payload);
        continue;
      }
      if (opcode === 0x0) {
        fragments.push(payload);
        if (fin) {
          emitMessage(fragmentsOpcode, Buffer.concat(fragments));
          fragments = [];
          fragmentsOpcode = 0;
        }
        continue;
      }
      if (!fin) {
        fragmentsOpcode = opcode;
        fragments = [payload];
        continue;
      }
      emitMessage(opcode, payload);
    }
  });
  socket.on('close', () => listeners.close?.());
  socket.on('error', () => listeners.close?.());

  return {
    onMessage(handler) {
      listeners.message = handler;
    },
    onClose(handler) {
      listeners.close = handler;
    },
    sendText(text) {
      sendFrame(socket, 0x1, Buffer.from(text, 'utf8'));
    },
    close() {
      try {
        sendFrame(socket, 0x8, Buffer.alloc(0));
        socket.end();
      } catch {
        socket.destroy();
      }
    },
  };
}

function sendFrame(socket, opcode, payload) {
  const mask = crypto.randomBytes(4);
  const len = payload.length;
  let header;
  if (len < 126) {
    header = Buffer.alloc(2);
    header[1] = 0x80 | len;
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[1] = 0x80 | 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[1] = 0x80 | 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  header[0] = 0x80 | opcode;
  const masked = Buffer.from(payload);
  for (let i = 0; i < masked.length; i++) masked[i] ^= mask[i % 4];
  socket.write(Buffer.concat([header, mask, masked]));
}

function randomId19() {
  let out = '';
  for (let i = 0; i < 19; i++) out += String(crypto.randomInt(0, 10));
  return out;
}

function uuid4() {
  return crypto.randomUUID();
}

/** 剥离音频流中途重复的 WAV 容器头（句界处服务端会重发，播出来是爆音）。 */
function stripEmbeddedWavHeaders(raw) {
  if (raw.length < 64) return raw;
  const riff = Buffer.from('RIFF');
  const cuts = [];
  let search = 12;
  while (search < raw.length) {
    const pos = raw.indexOf(riff, search);
    if (pos < 0) break;
    const end = validatedHeaderEnd(raw, pos);
    if (end != null) {
      cuts.push(pos, end);
      search = end;
    } else {
      search = pos + 4;
    }
  }
  if (cuts.length === 0) return raw;
  const parts = [];
  let cursor = 0;
  for (let i = 0; i < cuts.length; i += 2) {
    parts.push(raw.subarray(cursor, cuts[i]));
    cursor = cuts[i + 1];
  }
  parts.push(raw.subarray(cursor));
  return Buffer.concat(parts);
}

function validatedHeaderEnd(raw, pos) {
  if (pos + 16 > raw.length) return null;
  if (raw.toString('latin1', pos, pos + 4) !== 'RIFF') return null;
  if (raw.toString('latin1', pos + 8, pos + 12) !== 'WAVE') return null;
  let off = pos + 12;
  let sawFmt = false;
  while (off + 8 <= raw.length && off - pos <= 512) {
    const id = raw.toString('latin1', off, off + 4);
    const size = raw.readUInt32LE(off + 4);
    if (id === 'fmt ') {
      if (off + 16 > raw.length) return null;
      const rate = raw.readUInt32LE(off + 12);
      if (rate < 6000 || rate > 96000) return null;
      sawFmt = true;
    } else if (id === 'data') {
      return sawFmt ? off + 8 : null;
    }
    if (size === 0xffffffff || size > 512) return null;
    off += 8 + size + (size & 1);
  }
  return null;
}

function synthesizeDoubao({ cookie, text, speaker, rate, pitch }) {
  return new Promise((resolve, reject) => {
    openDoubaoWs({
      cookie,
      speaker,
      rate,
      pitch,
      timeoutMs: DOUBAO_TIMEOUT_MS,
    }).then(
      (ws) => {
        const chunks = [];
        let remoteError;
        let sawSentenceEnd = false;
        let finished = false;
        const finish = (err) => {
          if (finished) return;
          finished = true;
          clearTimeout(idleTimer);
          clearTimeout(overallTimer);
          ws.close();
          if (err) return reject(err);
          if (remoteError) {
            const error = new Error(remoteError);
            error.status = 502;
            return reject(error);
          }
          const bytes = stripEmbeddedWavHeaders(Buffer.concat(chunks));
          if (bytes.length === 0) return reject(new Error('豆包未返回音频数据'));
          resolve(bytes);
        };
        let idleTimer;
        let overallTimer;
        const armIdle = () => {
          clearTimeout(idleTimer);
          idleTimer = setTimeout(
            () => finish(),
            sawSentenceEnd ? 1200 : DOUBAO_TIMEOUT_MS,
          );
        };
        overallTimer = setTimeout(
          () => finish(new Error('豆包合成超时')),
          DOUBAO_TIMEOUT_MS,
        );
        ws.onClose(() => finish(remoteError ? null : new Error('豆包连接已关闭')));
        ws.onMessage((payload, isBinary) => {
          if (isBinary) {
            chunks.push(payload);
            armIdle();
            return;
          }
          let data;
          try {
            data = JSON.parse(payload);
          } catch {
            return;
          }
          const event = String(data?.event ?? '');
          if (event === 'error') {
            remoteError = String(data?.message ?? '豆包返回错误');
            finish();
            return;
          }
          if (typeof data?.code === 'number' && data.code !== 0) {
            remoteError = String(data?.message ?? `豆包返回错误码 ${data.code}`);
            finish();
            return;
          }
          if (event === 'sentence_start') {
            sawSentenceEnd = false;
            armIdle();
          } else if (event === 'sentence_end') {
            sawSentenceEnd = true;
            if (chunks.length > 0) armIdle();
          }
        });
        ws.sendText(JSON.stringify({ event: 'text', text }));
        ws.sendText(JSON.stringify({ event: 'finish' }));
        armIdle();
      },
      (err) => reject(err),
    );
  });
}

// ---------------------------------------------------------------- 入口

export async function handleTts(req, res, url) {
  if (req.method !== 'POST') {
    json(res, 405, { error: '仅支持 POST' });
    return;
  }
  const ip =
    (req.headers['x-forwarded-for'] || '').toString().split(',')[0].trim() ||
    req.socket.remoteAddress ||
    'unknown';
  if (!rateLimitOk(ip)) {
    json(res, 429, { error: '请求过于频繁，请稍后再试' });
    return;
  }

  let body;
  try {
    const raw = await readBody(req);
    body = JSON.parse(raw.toString('utf8') || '{}');
  } catch (err) {
    json(res, 400, { error: `请求体无效：${err.message}` });
    return;
  }

  const text = String(body.text ?? '').trim();
  if (text.length === 0) {
    json(res, 400, { error: '文本为空' });
    return;
  }
  if (text.length > MAX_CHARS) {
    json(res, 400, { error: `单次文本超过 ${MAX_CHARS} 字` });
    return;
  }
  const credential = String(req.headers['x-kele-tts-cred'] ?? '').trim();
  if (credential.length === 0) {
    json(res, 401, { error: '缺少凭据：请在设置页填写自己的 Cookie 或 API Key' });
    return;
  }

  const voice = String(body.voice ?? '').trim();
  try {
    if (url.pathname === '/tts/mimo') {
      audio(res, await synthesizeMimo(credential, text, voice));
      return;
    }
    if (url.pathname === '/tts/doubao') {
      const rate = clampInt(body.rate, -100, 100);
      const pitch = clampInt(body.pitch, -100, 100);
      audio(
        res,
        await synthesizeDoubao({
          cookie: credential,
          text,
          speaker: voice || 'zh_female_wenroutaozi_uranus_bigtts',
          rate,
          pitch,
        }),
      );
      return;
    }
    json(res, 404, { error: '未知的 TTS 引擎' });
  } catch (err) {
    const status = err.status === 401 || err.status === 403 ? 401 : 502;
    const detail = [err.message, err.detail].filter(Boolean).join(' · ');
    json(res, status, { error: friendlyMessage(status, detail) });
  }
}

/** 把上游原始报错翻成人能看懂的一句话（前端直接 toast 它）。 */
function friendlyMessage(status, detail) {
  const raw = String(detail ?? '');
  if (/login invalid|710012001|登录已过期/.test(raw)) {
    return '豆包登录已过期：请重新从浏览器复制 doubao.com 的完整 Cookie';
  }
  if (/invalid_key|Invalid API Key|Please provide valid API Key/i.test(raw)) {
    return 'MiMo API Key 无效或已过期，请在设置页重新填写';
  }
  if (/quota|insufficient|余额|额度/i.test(raw)) {
    return 'MiMo 账户额度不足，请检查账户余额';
  }
  if (/握手被拒（HTTP 200）|握手被拒/.test(raw) && status === 502) {
    return `豆包拒绝了这次请求：${raw.slice(0, 160)}`;
  }
  if (status === 401) return `凭据无效：${raw.slice(0, 160)}`;
  return raw.slice(0, 200) || '朗读合成失败';
}

function clampInt(value, min, max) {
  const num = Number(value);
  if (!Number.isFinite(num)) return 0;
  return Math.max(min, Math.min(max, Math.round(num)));
}

// 仅供本地自测脚本复用（生产路由只用 handleTts）。
export const __test__ = { openWs, makeSocket, stripEmbeddedWavHeaders };
