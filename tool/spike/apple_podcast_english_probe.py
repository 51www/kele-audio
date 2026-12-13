#!/usr/bin/env python3
"""M11.0 补充探测：英语听力类播客的可播率（回答「英语要不要接苹果源」）。"""
import json
import re
import statistics
import subprocess
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import quote

UA = "KeleAudioProbe/1.0"
KEYWORDS = ["英语", "英语听力", "英语口语", "雅思", "托福", "英语播客", "English learning"]
COUNTRIES = ["cn", "us"]


def get(url):
    return subprocess.run(
        ["curl", "-sL", "--compressed", "--max-time", "10", "-A", UA, url],
        capture_output=True, text=True, errors="replace",
    ).stdout


def jget(url):
    try:
        return json.loads(get(url))
    except Exception:
        return {}


def probe(url):
    fmt = "%{http_code}|%{time_starttransfer}|%{speed_download}|%{url_effective}"
    p = subprocess.run(
        ["curl", "-sL", "--max-time", "8", "-A", UA, "-r", "0-65535", "-o", "/dev/null", "-w", fmt, url],
        capture_output=True, text=True, errors="replace",
    )
    parts = p.stdout.split("|")
    if len(parts) < 4:
        return {"code": "000", "ttfb": 0.0, "speed": 0.0, "host": ""}
    c, t, s, f = parts
    return {
        "code": c,
        "ttfb": float(t or 0),
        "speed": float(s or 0) / 1024,
        "host": re.sub(r"^https?://([^/]+).*$", r"\1", f) if f else "",
    }


def main():
    shows = {}
    for kw in KEYWORDS:
        for c in COUNTRIES:
            url = ("https://itunes.apple.com/search?media=podcast&entity=podcast"
                   f"&term={quote(kw)}&country={c}&limit=20")
            for r in jget(url).get("results", []):
                cid = r.get("collectionId")
                if cid and cid not in shows:
                    shows[cid] = {
                        "id": cid,
                        "name": r.get("collectionName") or "",
                        "country": c,
                        "trackCount": r.get("trackCount") or 0,
                    }
    print(f"英语类节目去重：{len(shows)}")

    sample = sorted((s for s in shows.values() if s["trackCount"] >= 20),
                    key=lambda s: -s["trackCount"])[:10]

    def work(s):
        d = jget(f"https://itunes.apple.com/lookup?id={s['id']}"
                 f"&entity=podcastEpisode&limit=10&country={s['country']}")
        eps = [r for r in d.get("results", []) if r.get("wrapperType") == "podcastEpisode"]
        probes = []
        for e in eps[:2]:
            u = e.get("episodeUrl")
            if not u:
                probes.append({"code": "no_url", "ttfb": 0, "speed": 0, "host": "", "title": ""})
                continue
            pr = probe(u)
            pr["title"] = (e.get("trackName") or "")[:26]
            probes.append(pr)
        return {**s, "probes": probes}

    res = list(ThreadPoolExecutor(6).map(work, sample))
    for s in res:
        for p in s["probes"]:
            print(f"{s['name'][:24]:26} {p['code']:4} "
                  f"ttfb={p['ttfb'] * 1000:5.0f}ms {p['speed']:6.0f}KB/s "
                  f"{p['host']:26} {p['title']}")

    allp = [p for s in res for p in s["probes"]]
    ok = [p for p in allp if p["code"] in ("200", "206")]
    hosts = {}
    for p in allp:
        hosts[p["host"] or "?"] = hosts.get(p["host"] or "?", 0) + 1
    ttfb = [p["ttfb"] * 1000 for p in ok]
    spd = [p["speed"] for p in ok]
    print(f"\n可播 {len(ok)}/{len(allp)}")
    if ok:
        print(f"TTFB p50={statistics.median(ttfb):.0f}ms  max={max(ttfb):.0f}ms")
        print(f"速度 中位={statistics.median(spd):.0f}KB/s  min={min(spd):.0f}KB/s")
    print("托管分布:", json.dumps(hosts, ensure_ascii=False))


if __name__ == "__main__":
    main()