#!/usr/bin/env python3
"""M11.0 数据源验证：苹果播客目录覆盖率 + 音频可播率 + 网络表现。

只读探测，不下载完整音频：每个单集只请求 64KB（Range），用于判断能否播放。
用法：
    python3 tool/spike/apple_podcast_probe.py
输出：
    tool/spike/apple_podcast_result.json（原始数据）
"""

import json
import os
import re
import statistics
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import quote

OUT = os.path.join(os.path.dirname(__file__), "apple_podcast_result.json")

KEYWORDS = [
    "播客", "中文播客", "科技", "商业", "访谈", "故事", "读书",
    "悬疑", "情感", "历史", "电影", "英语",
]
COUNTRIES = ["cn", "us"]
UA = "KeleAudioProbe/1.0"
MAX_SHOWS = 16
EPISODES_PER_SHOW = 3
RANGE_BYTES = 65536
TIMEOUT = 8


def curl_json(url):
    p = subprocess.run(
        ["curl", "-sL", "--compressed", "--max-time", str(TIMEOUT), "-A", UA, url],
        capture_output=True, text=True, errors="replace",
    )
    try:
        return json.loads(p.stdout)
    except Exception:
        return None


def probe_media(url):
    """Range 请求探测音频：返回 {'code','type','ttfb','speed','ip','host'}"""
    fmt = "%{http_code}|%{content_type}|%{time_starttransfer}|%{speed_download}|%{remote_ip}|%{url_effective}"
    p = subprocess.run(
        ["curl", "-sL", "--max-time", str(TIMEOUT), "-A", UA,
         "-r", f"0-{RANGE_BYTES - 1}", "-o", "/dev/null", "-w", fmt, url],
        capture_output=True, text=True,
    )
    parts = p.stdout.strip().split("|")
    if len(parts) < 6:
        return {"code": "000", "type": "", "ttfb": None, "speed": 0, "ip": "", "host": "", "error": p.stderr.strip()[:120]}
    host = re.sub(r"^https?://([^/]+).*$", r"\1", parts[5])
    return {
        "code": parts[0],
        "type": parts[1].split(";")[0],
        "ttfb": float(parts[2] or 0) or None,
        "speed": float(parts[3] or 0),
        "ip": parts[4],
        "host": host,
    }


def is_cjk(s):
    return bool(re.search(r"[\u4e00-\u9fff]", s or ""))


def main():
    t0 = time.time()
    out = {"started_at": time.strftime("%Y-%m-%d %H:%M:%S"), "searches": [], "shows": []}

    # ── 1. 目录覆盖：各关键词在 cn / us 的搜索结果
    shows = {}
    for kw in KEYWORDS:
        for c in COUNTRIES:
            url = ("https://itunes.apple.com/search?media=podcast&entity=podcast"
                   f"&term={quote(kw)}&country={c}&limit=25")
            data = curl_json(url)
            results = (data or {}).get("results", [])
            out["searches"].append({
                "keyword": kw, "country": c, "count": len(results),
                "with_feed": sum(1 for r in results if r.get("feedUrl")),
                "with_episodes": sum(1 for r in results if (r.get("trackCount") or 0) > 0),
            })
            for r in results:
                cid = r.get("collectionId")
                if not cid:
                    continue
                if cid not in shows:
                    shows[cid] = {
                        "collectionId": cid,
                        "name": r.get("collectionName") or r.get("trackName") or "",
                        "artist": r.get("artistName") or "",
                        "country": c,
                        "store": r.get("country") or c,
                        "feedUrl": r.get("feedUrl") or "",
                        "trackCount": r.get("trackCount") or 0,
                        "cjk": is_cjk(r.get("collectionName") or ""),
                        "genre": r.get("primaryGenreName") or "",
                    }

    # ── 2. 选样：中文优先，覆盖不同体量
    pool = [s for s in shows.values() if s["feedUrl"]]
    zh = sorted([s for s in pool if s["cjk"]], key=lambda s: -s["trackCount"])[: MAX_SHOWS - 4]
    en = sorted([s for s in pool if not s["cjk"]], key=lambda s: -s["trackCount"])[:4]
    sample = zh + en

    # ── 3. 逐个节目：单集列表 + 抽样探测
    def work(show):
        rec = dict(show)
        d = curl_json(
            f"https://itunes.apple.com/lookup?id={show['collectionId']}"
            f"&entity=podcastEpisode&limit=25&country={show['country']}"
        )
        results = (d or {}).get("results", [])
        eps = [r for r in results if r.get("wrapperType") == "podcastEpisode"]
        rec["episodes_returned"] = len(eps)
        rec["episode_fields_missing"] = sum(
            1 for e in eps if not e.get("episodeUrl") or not e.get("trackTimeMillis")
        )
        # 抽样：最新 / 中间 / 最旧
        idx = sorted({0, len(eps) // 2, len(eps) - 1}) if len(eps) >= 3 else list(range(len(eps)))
        probes = []
        for i in idx:
            e = eps[i]
            u = e.get("episodeUrl")
            item = {
                "title": (e.get("trackName") or "")[:60],
                "release": (e.get("releaseDate") or "")[:10],
                "duration_min": round((e.get("trackTimeMillis") or 0) / 60000, 1),
                "ext": e.get("episodeFileExtension") or "",
                "url_host": re.sub(r"^https?://([^/]+).*$", r"\1", u or ""),
            }
            if u:
                item.update(probe_media(u))
            else:
                item["code"] = "no_url"
            probes.append(item)
        rec["probes"] = probes
        # 分发侧：RSS 可达性（L2 备用通道）
        fr = subprocess.run(
            ["curl", "-sL", "--max-time", str(TIMEOUT), "-A", UA, "-o", "/dev/null",
             "-w", "%{http_code}|%{time_starttransfer}", show["feedUrl"]],
            capture_output=True, text=True,
        )
        fp = fr.stdout.strip().split("|")
        rec["feed_probe"] = {
            "code": fp[0] if fp else "000",
            "ttfb": float(fp[1]) if len(fp) > 1 and fp[1] else None,
        }
        return rec

    with ThreadPoolExecutor(max_workers=6) as pool_exec:
        out["shows"] = list(pool_exec.map(work, sample))

    # ── 4. 汇总
    all_probes = [p for s in out["shows"] for p in s["probes"]]
    ok = [p for p in all_probes if p.get("code") in ("200", "206")]
    ttfb = sorted(p["ttfb"] for p in ok if p.get("ttfb"))
    hosts = {}
    for p in all_probes:
        h = p.get("host") or p.get("url_host") or "?"
        hosts[h] = hosts.get(h, 0) + 1
    fail = [p for p in all_probes if p.get("code") not in ("200", "206")]

    out["summary"] = {
        "elapsed_sec": round(time.time() - t0, 1),
        "keywords_tested": len(KEYWORDS) * len(COUNTRIES),
        "unique_shows_found": len(shows),
        "cjk_shows_found": sum(1 for s in shows.values() if s["cjk"]),
        "shows_sampled": len(out["shows"]),
        "episodes_probed": len(all_probes),
        "playable": len(ok),
        "playable_rate": round(len(ok) / len(all_probes), 3) if all_probes else 0,
        "ttfb_p50_ms": round(statistics.median(ttfb) * 1000) if ttfb else None,
        "ttfb_p90_ms": round(ttfb[int(len(ttfb) * 0.9) - 1] * 1000) if len(ttfb) > 1 else None,
        "failures": [{"code": p.get("code"), "host": p.get("host") or p.get("url_host")} for p in fail],
        "hosts": dict(sorted(hosts.items(), key=lambda kv: -kv[1])),
        "feed_ok": sum(1 for s in out["shows"] if s["feed_probe"]["code"] in ("200", "206")),
        "shows_truncated_200": sum(1 for s in out["shows"] if s["episodes_returned"] >= 25),
    }

    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)

    s = out["summary"]
    print(json.dumps(s, ensure_ascii=False, indent=2))
    print(f"\n明细：{OUT}")


if __name__ == "__main__":
    main()