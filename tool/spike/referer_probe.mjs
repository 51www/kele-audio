// A 方案验证探针：B 站音频 CDN 是否允许「空 Referer」直连。
//
// 背景：Web 版现在所有音频都经 server.mjs 的 /audio 反代出去，机房 IP 承载全站
// 流量。若 CDN 对空 Referer 放行，浏览器可直接拉流（媒体元素不需要 CORS），
// 就能把最大一块暴露面搬出机房 IP。
//
//   node tool/spike/referer_probe.mjs
//
// 用法要点：WBI 签名照抄 lib/core/api/wbi_signer.dart，节流 450ms，不打硬刷。
// 输出：逐条候选地址 × 5 种头部组合的状态码，结论写 tool/spike/referer_probe.json

import fs from 'node:fs';
import crypto from 'node:crypto';
import path from 'node:path';

const UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
const HOME = 'https://www.bilibili.com';
const SEARCH_HOME = 'https://search.bilibili.com';
const API = 'https://api.bilibili.com';
const GAP = 450;
const OUT = path.join('tool', 'spike', 'referer_probe.json');

const MIXIN_TAB = [
  46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
  33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40, 61,
  26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36,
  20, 34, 44, 52,
];

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function mixinKey(orig) {
  let s = '';
  for (let i = 0; i < 32; i++) s += orig[MIXIN_TAB[i]];
  return s;
}

function extractKey(url) {
  const name = url.slice(url.lastIndexOf('/') + 1);
  const dot = name.lastIndexOf('.');
  return dot > 0 ? name.slice(0, dot) : name;
}

function sign(params, imgUrl, subUrl) {
  const mixin = mixinKey(extractKey(imgUrl) + extractKey(subUrl));
  params.wts = Math.floor(Date.now() / 1000);
  const query = Object.keys(params)
    .sort()
    .filter((k) => params[k] !== undefined && params[k] !== null)
    .map(
      (k) =>
        `${encodeURIComponent(k)}=${encodeURIComponent(
          String(params[k]).replace(/[!'()*]/g, ''),
        )}`,
    )
    .join('&');
  params.w_rid = crypto.createHash('md5').update(query + mixin).digest('hex');
  return `${query}&w_rid=${params.w_rid}`;
}

let cookieJar = {};

function absorbCookies(res) {
  const raw = res.headers.getSetCookie?.() ?? [];
  for (const line of raw) {
    const [pair] = line.split(';');
    const idx = pair.indexOf('=');
    if (idx > 0) cookieJar[pair.slice(0, idx).trim()] = pair.slice(idx + 1).trim();
  }
}

const cookieHeader = () =>
  Object.entries(cookieJar)
    .map(([k, v]) => `${k}=${v}`)
    .join('; ');

async function api(pathname, params, referer, signed) {
  let qs = new URLSearchParams(params).toString();
  if (signed) qs = sign({ ...params }, WBI.img, WBI.sub);
  const url = `${API}${pathname}?${qs}`;
  const headers = {
    'user-agent': UA,
    referer,
    'accept-language': 'zh-CN,zh;q=0.9',
  };
  if (cookieHeader()) headers.cookie = cookieHeader();
  const res = await fetch(url, { headers });
  absorbCookies(res);
  const body = await res.json().catch(() => ({}));
  await sleep(GAP);
  return { status: res.status, body };
}

const WBI = { img: '', sub: '' };

async function bootstrap() {
  const res = await fetch(`${API}/x/web-interface/nav`, {
    headers: { 'user-agent': UA, referer: `${HOME}/` },
  });
  absorbCookies(res);
  const body = await res.json();
  const img = body?.data?.wbi_img?.img_url ?? '';
  const sub = body?.data?.wbi_img?.sub_url ?? '';
  if (!img || !sub) throw new Error('nav 未返回 wbi_img，可能已被风控');
  WBI.img = img;
  WBI.sub = sub;
  await sleep(GAP);
  console.log(`WBI keys ok · buvid3=${cookieJar.buvid3 ? '有' : '无'}`);
}

async function pickSample() {
  const kw = process.argv[2] ?? '有声小说';
  const s = await api(
    '/x/web-interface/wbi/search/type',
    { search_type: 'video', keyword: kw, page: 1, page_size: 10 },
    `${SEARCH_HOME}/video?keyword=${encodeURIComponent(kw)}`,
    true,
  );
  const list = s.body?.data?.result ?? [];
  if (!list.length) throw new Error(`搜索无结果（http ${s.status} code=${s.body?.code}）`);
  const pick = list[0];
  const bvid = pick.bvid;
  const title = String(pick.title ?? '')
    .replace(/<[^>]*>/g, '')
    .trim();
  const v = await api('/x/web-interface/view', { bvid }, `${HOME}/video/${bvid}`, false);
  const cid = v.body?.data?.cid;
  if (!cid) throw new Error(`view 无 cid（code=${v.body?.code}）`);
  console.log(`样本 · ${bvid} · ${title} · cid=${cid}`);
  return { bvid, cid, title };
}

async function getAudioUrls({ bvid, cid }) {
  const p = await api(
    '/x/player/wbi/playurl',
    { bvid, cid, fnval: 16, fnver: 0, fourk: 1 },
    `${HOME}/video/${bvid}`,
    true,
  );
  const audio = p.body?.data?.dash?.audio ?? [];
  if (!audio.length) {
    throw new Error(`playurl 无音轨（http ${p.status} code=${p.body?.code} msg=${p.body?.message}）`);
  }
  audio.sort((a, b) => (b.bandwidth ?? 0) - (a.bandwidth ?? 0));
  const urls = [];
  for (const a of audio) {
    for (const u of [a.baseUrl, ...(a.backupUrl ?? [])]) {
      if (u && !urls.includes(u)) urls.push(u.replace(/^http:/, 'https:'));
    }
  }
  console.log(`音轨 ${audio.length} 条 · 候选地址 ${urls.length} 个`);
  return urls;
}

const CASES = [
  { name: 'UA + Referer=www.bilibili.com（现状基线）', referer: `${HOME}/`, ua: true },
  { name: 'UA only（无 Referer ← 关键）', referer: null, ua: true },
  { name: 'UA + Referer=example.com（外站）', referer: 'https://example.com/', ua: true },
  { name: 'UA + Referer=localhost:8088（自建站）', referer: 'http://localhost:8088/', ua: true },
  { name: '无 UA 无 Referer（参考）', referer: null, ua: false },
];

async function probe(url, { referer, ua }) {
  const headers = { accept: '*/*', range: 'bytes=0-2047', 'accept-encoding': 'identity' };
  if (ua) headers['user-agent'] = UA;
  if (referer) headers.referer = referer;
  const t0 = Date.now();
  try {
    const res = await fetch(url, { headers });
    const buf = Buffer.from(await res.arrayBuffer());
    return {
      status: res.status,
      type: res.headers.get('content-type') ?? '-',
      bytes: buf.length,
      head: buf.subarray(0, 12).toString('hex'),
      ms: Date.now() - t0,
    };
  } catch (e) {
    return { status: -1, error: String(e.message ?? e), ms: Date.now() - t0 };
  }
}

const hostOf = (u) => {
  try {
    return new URL(u).host;
  } catch {
    return '?';
  }
};

const main = async () => {
  await bootstrap();
  const sample = await pickSample();
  const urls = await getAudioUrls(sample);
  const targets = urls.slice(0, 3);

  const rows = [];
  for (const url of targets) {
    console.log(`\n── ${hostOf(url)}`);
    for (const c of CASES) {
      const r = await probe(url, c);
      rows.push({ host: hostOf(url), case: c.name, referer: c.referer, ...r });
      const tag = r.status === 206 || r.status === 200 ? 'OK ' : 'NG ';
      console.log(`   ${tag} ${String(r.status).padEnd(4)} ${c.name.padEnd(38, ' ')} ${r.type} ${r.bytes}B ${r.ms}ms`);
      await sleep(120);
    }
  }

  const key = rows.filter((r) => r.case.includes('关键'));
  const baseline = rows.filter((r) => r.case.includes('基线'));
  const noRefererOk = key.filter((r) => r.status === 206 || r.status === 200);
  const baselineOk = baseline.filter((r) => r.status === 206 || r.status === 200);

  const conclusion =
    baselineOk.length === 0
      ? '样本地址本身取不到字节，结论无效（先查网络/取址）'
      : noRefererOk.length === baselineOk.length
        ? 'A 方案成立：空 Referer 可直连，能把音频搬出机房 IP'
        : noRefererOk.length === 0
          ? 'A 方案不成立：CDN 强制校验 Referer，音频只能继续走反代'
          : '部分成立：仅部分 CDN 节点放行空 Referer，需按 host 挑地址';

  console.log(`\n结论：${conclusion}`);
  fs.writeFileSync(
    OUT,
    JSON.stringify({ run_at: new Date().toISOString(), sample, conclusion, rows }, null, 2),
  );
  console.log(`明细已写入 ${OUT}`);
};

main().catch((e) => {
  console.error(`探针失败：${e.stack || e}`);
  process.exitCode = 1;
});
