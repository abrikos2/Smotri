#!/usr/bin/env python3
"""Local-only Xray helper for Smotri. Never print subscriptions or server credentials."""
import argparse
import base64
import getpass
import json
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

PORT = 17809
MAX_BYTES = 4 * 1024 * 1024
EXCLUDED = ("белыйсписок", "белыесписки", "белыхсписков", "белогосписка", "whitelist", "allowlist")
AUTO = ("автовыбор", "автоматическийвыбор", "autoselect", "automaticselection", "autoselection")


def normalized(label):
    return "".join(c for c in label.casefold().replace("ё", "е") if c.isalnum())


def permitted(label):
    key = normalized(label)
    return bool(key) and not any(word in key for word in EXCLUDED + AUTO)


def from_uri(line):
    try:
        uri = urllib.parse.urlsplit(line)
        if uri.scheme.lower() != "vless" or not uri.hostname or not uri.port:
            return None
        name = urllib.parse.unquote(uri.fragment)
        if not permitted(name):
            return None
        identity = str(uuid.UUID(urllib.parse.unquote(uri.username or "")))
        params = dict(urllib.parse.parse_qsl(uri.query, keep_blank_values=True))
        network = params.get("type", "tcp").lower()
        if network not in ("tcp", "raw") or params.get("security") != "reality":
            return None
        if not params.get("pbk") or not params.get("fp") or not params.get("sni"):
            return None
        if params.get("headerType", "none") != "none":
            return None
        user = {"id": identity, "encryption": params.get("encryption", "none")}
        if params.get("flow"):
            user["flow"] = params["flow"]
        return {"protocol": "vless", "settings": {"vnext": [
            {"address": uri.hostname, "port": uri.port, "users": [user]}]},
            "streamSettings": {"network": "raw", "security": "reality",
                "realitySettings": {"serverName": params["sni"], "fingerprint": params["fp"],
                "password": params["pbk"], "shortId": params.get("sid", ""),
                "spiderX": params.get("spx", "")}}}
    except (ValueError, UnicodeError):
        return None


def from_json_profile(profile):
    # Only import individually named profiles. Do not copy opaque aggregate
    # profiles, inbounds, DNS, routing, scripts, file paths or logging settings.
    if not isinstance(profile, dict):
        return None
    name = next((profile.get(k) for k in ("remarks", "name", "ps") if isinstance(profile.get(k), str)), "")
    if not permitted(name):
        return None
    raw = profile.get("outbounds")
    if not isinstance(raw, list):
        return None
    candidates = [v for v in raw if isinstance(v, dict) and v.get("protocol") == "vless"]
    if len(candidates) != 1:
        return None
    out = candidates[0]
    tag = out.get("tag", "")
    if isinstance(tag, str) and any(word in normalized(tag) for word in EXCLUDED):
        return None
    stream = out.get("streamSettings")
    settings = out.get("settings")
    if not isinstance(stream, dict) or not isinstance(settings, dict):
        return None
    if stream.get("network", "tcp") not in ("tcp", "raw") or stream.get("security") != "reality":
        return None
    reality = stream.get("realitySettings")
    if not isinstance(reality, dict):
        return None
    password = reality.get("password") or reality.get("publicKey")
    if not isinstance(password, str) or not password:
        return None
    if not all(isinstance(reality.get(k), str) and reality[k] for k in ("serverName", "fingerprint")):
        return None
    nodes = settings.get("vnext")
    if not isinstance(nodes, list) or len(nodes) != 1 or not isinstance(nodes[0], dict):
        return None
    node = nodes[0]
    users = node.get("users")
    if not isinstance(users, list) or len(users) != 1 or not isinstance(users[0], dict):
        return None
    if not isinstance(node.get("address"), str) or not node["address"] or type(node.get("port")) is not int or not 1 <= node["port"] <= 65535:
        return None
    try:
        user = {"id": str(uuid.UUID(users[0]["id"])), "encryption": users[0].get("encryption", "none")}
    except (ValueError, KeyError, TypeError, AttributeError):
        return None
    if not isinstance(user["encryption"], str):
        return None
    if isinstance(users[0].get("flow"), str):
        user["flow"] = users[0]["flow"]
    result = {"serverName": reality["serverName"], "fingerprint": reality["fingerprint"], "password": password}
    for key in ("shortId", "spiderX", "mldsa65Verify"):
        if isinstance(reality.get(key), str):
            result[key] = reality[key]
    return {"protocol": "vless", "settings": {"vnext": [
        {"address": node["address"], "port": node["port"], "users": [user]}]},
        "streamSettings": {"network": "raw", "security": "reality", "realitySettings": result}}


def parse_subscription(data):
    if len(data) > MAX_BYTES:
        raise ValueError("Слишком большой ответ подписки")
    text = data.decode("utf-8-sig").strip()
    if not text:
        return []
    if not text.startswith(("[", "{", "vless://")):
        try:
            compact = "".join(text.split())
            text = base64.b64decode(compact + "=" * (-len(compact) % 4), altchars=b"-_", validate=True).decode("utf-8-sig").strip()
        except (ValueError, UnicodeError):
            return []
    if text.startswith(("[", "{")):
        obj = json.loads(text)
        if isinstance(obj, dict):
            obj = obj.get("configs", [obj])
        if not isinstance(obj, list):
            return []
        values = [from_json_profile(profile) for profile in obj]
    else:
        values = [from_uri(line.strip()) for line in text.splitlines()]
    result, seen = [], set()
    for entry in values:
        if entry:
            key = json.dumps(entry, sort_keys=True, ensure_ascii=False)
            if key not in seen:
                seen.add(key)
                result.append(entry)
    return result


def make_config(nodes):
    if not nodes:
        raise ValueError("Нет поддерживаемых именованных VLESS TCP REALITY серверов")
    # Deny-by-default if the balancer has no healthy candidates. Only named,
    # filtered nodes enter the observation and balancing groups.
    outbounds = [{"protocol": "blackhole", "tag": "blocked"}]
    outbounds.extend(dict(node, tag=f"node-{i}") for i, node in enumerate(nodes))
    return {"log": {"loglevel": "none"},
            "inbounds": [{"listen": "127.0.0.1", "port": PORT, "protocol": "http",
                          "tag": "smotri-local", "settings": {}}],
            "outbounds": outbounds,
            "observatory": {"subjectSelector": ["node-"], "probeUrl": "https://www.google.com/generate_204",
                            "probeInterval": "30s", "enableConcurrency": True},
            "routing": {"rules": [
                {"type": "field", "inboundTag": ["smotri-local"], "domain": ["full:api.anilibria.app"], "balancerTag": "auto"},
                {"type": "field", "inboundTag": ["smotri-local"], "outboundTag": "blocked"}],
                "balancers": [{"tag": "auto", "selector": ["node-"], "fallbackTag": "blocked",
                               "strategy": {"type": "leastPing"}}]}}


def read_subscription(path):
    if path:
        with Path(path).open("rb") as f:
            return f.read(MAX_BYTES + 1)
    # Enter the secret in a hidden terminal prompt, not as a command argument.
    link = getpass.getpass("HTTPS-ссылка подписки (скрытый ввод): ").strip()
    url = urllib.parse.urlsplit(link)
    if url.scheme != "https" or not url.hostname or url.username or url.password:
        raise ValueError("Требуется обычная HTTPS-подписка")
    # Do not forward the private subscription to a configured system proxy.
    # Refuse redirects rather than leaking it to an unexpected host.
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    req = urllib.request.Request(link, headers={"Accept": "*/*", "User-Agent": "Smotri/1.0"})
    with opener.open(req, timeout=20) as response:
        return response.read(MAX_BYTES + 1)


def main():
    parser = argparse.ArgumentParser(description="Независимый локальный Xray для Smotri")
    parser.add_argument("--file", help="Локальный файл подписки или экспорт JSON")
    args = parser.parse_args()
    binary = shutil.which("xray")
    if not binary:
        print("Установи Xray: brew install xray", file=sys.stderr)
        return 2
    try:
        nodes = parse_subscription(read_subscription(args.file))
        config = json.dumps(make_config(nodes), ensure_ascii=False).encode("utf-8")
    except Exception:
        print("Не удалось импортировать подписку. Поддерживаются открытые HTTPS-списки VLESS TCP REALITY и именованные JSON-профили. Защищённые, неподдерживаемые и неназванные профили не используются.", file=sys.stderr)
        return 2
    # Configuration stays in memory/stdin. No secret command arguments or logs.
    print(f"Допустимых серверов: {len(nodes)}. Локальный HTTP 127.0.0.1:{PORT}.", flush=True)
    print("Остановить помощник: Ctrl+C. Подписку заново загрузит следующий запуск.", flush=True)
    child = None
    try:
        child = subprocess.Popen([binary, "run", "-config", "stdin"], stdin=subprocess.PIPE,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        child.stdin.write(config)
        child.stdin.close()
        status = child.wait()
        if status:
            print("Xray завершился с ошибкой. Проверь версию ядра и свободен ли локальный порт.", file=sys.stderr)
        return status
    except KeyboardInterrupt:
        return 0
    except OSError:
        print("Не удалось запустить Xray.", file=sys.stderr)
        return 2
    finally:
        if child is not None and child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=3)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


if __name__ == "__main__":
    raise SystemExit(main())
