"""Read-only public metadata smoke check. No video bytes, URLs or tokens are logged.
A network/service outage is diagnostic, not a deterministic test failure.
"""
import json
import urllib.parse
import urllib.request
import urllib.error
import unicodedata

BASE = "https://api.anilibria.app/api/v1"
TITLE = "Восхождение в тени!"
YEAR = 2022
ALIAS = "kage-no-jitsuryokusha-ni-naritakute"

def key(text):
    return "".join(c for c in unicodedata.normalize("NFKC", text).casefold() if c.isalnum())

def request(path, params=None):
    url = BASE + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Accept": "application/json", "User-Agent": "Smotri-Metadata-Smoke/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=12) as response:
            print(f"{path}: HTTP {response.status}")
            return json.load(response)
    except urllib.error.HTTPError as error:
        print(f"{path}: HTTP {error.code}")
        if error.code in (401, 403, 429, 451):
            raise SystemExit(2)
    except (OSError, ValueError) as error:
        print(f"{path}: {type(error).__name__}")
    return None

def exact(item):
    if not isinstance(item, dict):
        return False
    name = item.get("name") or {}
    return item.get("year") == YEAR and (
        key(str(name.get("main") or "")) == key(TITLE) or
        key(str(item.get("alias") or "")) == key(ALIAS)
    )

def find_unique(items):
    found = {item["id"]: item for item in items if exact(item) and isinstance(item.get("id"), int)}
    print(f"Confirmed 2022 title matches: {len(found)}")
    if len(found) > 1:
        print("Ambiguous release metadata; no automatic choice.")
        raise SystemExit(1)
    return next(iter(found.values()), None)

def main():
    quick = request("/app/search/releases", {"query": TITLE.rstrip("!")})
    release = find_unique(quick if isinstance(quick, list) else [])
    if not release:
        result = request("/anime/catalog/releases", {"f[search]": TITLE.rstrip("!"), "limit": 30})
        release = find_unique(result.get("data", []) if isinstance(result, dict) else [])
    if not release:
        result = request("/app/search/releases", {"query": ALIAS})
        release = find_unique(result if isinstance(result, list) else [])
    if not release:
        print("No confirmed release found by the public metadata API.")
        return 1
    print(f"Release ID: {release['id']}; year: {release['year']}")
    detail = request("/anime/releases/" + str(release["id"]))
    if not isinstance(detail, dict):
        print("Release detail unavailable.")
        return 1
    episodes = detail.get("episodes") or []
    counts = {quality: 0 for quality in ("hls_480", "hls_720", "hls_1080")}
    for episode in episodes:
        if isinstance(episode, dict):
            for quality in counts:
                value = episode.get(quality)
                if isinstance(value, str) and value.startswith("https://"):
                    counts[quality] += 1
    print(f"Episode count: {len(episodes)}")
    print("Nonempty HTTPS stream fields by quality:", counts)
    print("Metadata only: actual video playback is not verified.")
    return 0 if episodes and any(counts.values()) else 1

if __name__ == "__main__":
    raise SystemExit(main())
