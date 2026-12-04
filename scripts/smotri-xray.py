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
import urllib.error
import ssl
import socket
import time
import threading
from collections import Counter
import uuid
from pathlib import Path

PORT = 17809
MAX_BYTES = 4 * 1024 * 1024
EXCLUDED = ("белыйсписок", "белыесписки", "белыхсписков", "белогосписка", "whitelist", "allowlist", "осталосьтрафика", "remainingtraffic")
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


def profile_name(profile):
    if not isinstance(profile, dict):
        return ""
    return next((profile[k] for k in ("remarks", "name", "ps", "title")
                 if isinstance(profile.get(k), str) and profile[k].strip()), "")


def unpack_profiles(obj):
    if isinstance(obj, list):
        return obj
    if isinstance(obj, dict):
        for key in ("configs", "profiles", "servers", "data"):
            if isinstance(obj.get(key), list):
                return obj[key]
            if isinstance(obj.get(key), dict):
                nested = obj[key]
                if any(isinstance(nested.get(k), list) for k in ("configs", "profiles", "servers")):
                    return unpack_profiles(nested)
        return [obj]
    return []


def inspect_subscription(data):
    """Return sanitized aggregate counts only, never raw values from a subscription."""
    stats = Counter()
    if len(data) > MAX_BYTES:
        return [], "oversize", stats
    try:
        text = data.decode("utf-8-sig").strip()
    except UnicodeError:
        return [], "binary", stats
    if not text:
        return [], "empty", stats
    if text.startswith("<"):
        return [], "html", stats
    if text.lower().startswith("happ://"):
        return [], "happ-link", stats
    encoding = ""
    if not text.startswith(("[", "{")) and "://" not in text:
        try:
            compact = "".join(text.split()).translate(str.maketrans("-_", "+/"))
            text = base64.b64decode(compact + "=" * (-len(compact) % 4),
                                    validate=True).decode("utf-8-sig").strip()
            encoding = "base64/"
        except (ValueError, UnicodeError):
            return [], "unknown", stats
    if text.lower().startswith("happ://"):
        return [], encoding + "happ-link", stats
    values = []
    if text.startswith(("[", "{")):
        try:
            obj = json.loads(text)
        except (ValueError, RecursionError):
            return [], encoding + "invalid-json", stats
        if not isinstance(obj, (dict, list)):
            return [], encoding + "unknown-json", stats
        profiles = unpack_profiles(obj)
        stats["entries"] = len(profiles)
        for profile in profiles:
            if not isinstance(profile, dict):
                stats["unsupported"] += 1
                continue
            name = profile_name(profile)
            # A wrapper may carry the name while its nested config contains outbounds.
            raw = profile.get("config")
            if isinstance(raw, dict):
                inner_name = profile_name(raw)
                if inner_name and not permitted(inner_name):
                    stats["excluded"] += 1
                    continue
                profile = dict(raw)
            if not name or not normalized(name):
                stats["unnamed"] += 1
                continue
            if not permitted(name):
                stats["excluded"] += 1
                continue
            profile = dict(profile, remarks=name)
            entry = from_json_profile(profile)
            if entry:
                values.append(entry)
            else:
                stats["unsupported"] += 1
        kind = encoding + "json"
    elif "://" in text:
        lines = [line.strip() for line in text.splitlines()
                 if line.strip() and not line.lstrip().startswith("#")]
        stats["entries"] = len(lines)
        for line in lines:
            try:
                uri = urllib.parse.urlsplit(line)
                name = urllib.parse.unquote(uri.fragment)
                if uri.scheme.lower() != "vless":
                    stats["unsupported"] += 1
                    continue
                if not normalized(name):
                    stats["unnamed"] += 1
                    continue
                if not permitted(name):
                    stats["excluded"] += 1
                    continue
                entry = from_uri(line)
                if entry:
                    values.append(entry)
                else:
                    stats["unsupported"] += 1
            except (ValueError, UnicodeError):
                stats["unsupported"] += 1
        kind = encoding + "uri-list"
    else:
        return [], encoding + "unknown", stats
    result, seen = [], set()
    for entry in values:
        key = json.dumps(entry, sort_keys=True, ensure_ascii=False)
        if key not in seen:
            seen.add(key)
            result.append(entry)
        else:
            stats["duplicates"] += 1
    stats["accepted"] = len(result)
    return result, kind, stats


def parse_subscription(data):
    return inspect_subscription(data)[0]


def print_import_report(kind, stats):
    print("Формат ответа: " + kind)
    for key, label in (
        ("entries", "Записей в ответе"),
        ("accepted", "Допустимых серверов"),
        ("excluded", "Исключено по названию (белые списки, авто-профили и служебные записи)"),
        ("unnamed", "Без названия"),
        ("unsupported", "Неподдерживаемый формат или параметры"),
        ("duplicates", "Дубликаты"),
    ):
        print(f"{label}: {stats[key]}")


class SubscriptionError(Exception):
    """Only fixed, non-secret diagnostic text is permitted here."""


def origin(url):
    parts = urllib.parse.urlsplit(url)
    return parts.scheme.lower(), parts.hostname, parts.port or 443


class SameOriginRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        try:
            target = urllib.parse.urlsplit(newurl)
            allowed = (target.scheme == "https" and not target.username and not target.password
                       and origin(req.full_url) == origin(newurl))
        except ValueError:
            allowed = False
        if not allowed:
            raise SubscriptionError("HTTP-перенаправление на другой адрес заблокировано. Нужна прямая ссылка или локальный JSON-экспорт.")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


# Restrict the loopback proxy to known provider domains. Unknown web assets
# are denied rather than making an unrestricted local proxy.
PROVIDER_DOMAINS = (
    "full:api.anilibria.app", "full:api.yani.tv", "domain:yani.tv",
    "domain:yummyani.me", "domain:animego.org", "domain:animego.me", "domain:aniboom.one",
    "domain:aniboom.tv", "full:plapi.cdnvideohub.com",
    "domain:vkuser.net", "domain:okcdn.ru",
)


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
                {"type": "field", "inboundTag": ["smotri-local"], "domain": list(PROVIDER_DOMAINS), "balancerTag": "auto"},
                {"type": "field", "inboundTag": ["smotri-local"], "outboundTag": "blocked"}],
                "balancers": [{"tag": "auto", "selector": ["node-"], "fallbackTag": "blocked",
                               "strategy": {"type": "leastPing"}}]}}


def subscription_tls_context():
    # Prefer the OS trust store on macOS if the optional dependency is installed.
    # Do not monkey-patch ssl, disable verification, or retry a rejected certificate.
    if sys.platform == "darwin" and sys.version_info >= (3, 10):
        try:
            import truststore
        except ImportError:
            pass
        else:
            context = truststore.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            context.verify_mode = ssl.CERT_REQUIRED
            context.check_hostname = True
            return context, "macOS system trust"
    context = ssl.create_default_context()
    return context, "Python CA store"


def tls_failure_reason(error):
    # The raw exception message can contain server names. Report only fixed text
    # and a numeric certificate verification code, if provided by OpenSSL.
    if isinstance(error, ssl.SSLCertVerificationError):
        code = getattr(error, "verify_code", None)
        reasons = {
            9: "Срок действия сертификата ещё не начался.",
            10: "Истёк срок действия сертификата.",
            18: "Самоподписанный сертификат не является доверенным.",
            19: "Недоверенный сертификат в цепочке.",
            20: "Не найден доверенный сертификат издателя.",
            21: "Не удалось проверить цепочку сертификатов.",
            62: "Имя сервера не соответствует сертификату.",
        }
        suffix = f" (код {code})" if isinstance(code, int) else ""
        return "Проверка TLS-сертификата не пройдена" + suffix + ". " + reasons.get(code, "Сертификат не подтверждён доверенным хранилищем.")
    return "Ошибка TLS-соединения (протокол или рукопожатие)."


def read_subscription(path):
    if path:
        with Path(path).open("rb") as f:
            return f.read(MAX_BYTES + 1)
    # Enter the secret in a hidden terminal prompt, not as a command argument.
    link = getpass.getpass("HTTPS-ссылка подписки (скрытый ввод): ").strip()
    url = urllib.parse.urlsplit(link)
    if url.scheme != "https" or not url.hostname or url.username or url.password:
        raise SubscriptionError("Требуется обычная HTTPS-подписка.")
    # Do not forward the private subscription to a configured system proxy.
    context, trust_source = subscription_tls_context()
    print("Проверка TLS: " + trust_source, flush=True)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), SameOriginRedirect(),
                                        urllib.request.HTTPSHandler(context=context))
    req = urllib.request.Request(link, headers={"Accept": "application/json, text/plain, */*;q=0.1",
                                               "Accept-Encoding": "identity", "User-Agent": "Smotri/1.0"})
    try:
        with opener.open(req, timeout=20) as response:
            mime = response.headers.get_content_type()
            known = {"application/json", "text/plain", "text/html", "application/octet-stream"}
            print(f"HTTP: {response.status}; Content-Type: {mime if mime in known else 'other'}")
            return response.read(MAX_BYTES + 1)
    except urllib.error.HTTPError as error:
        raise SubscriptionError(f"HTTP {error.code}: сервер подписки не вернул данные.") from None
    except urllib.error.URLError as error:
        if isinstance(error.reason, ssl.SSLError):
            reason = tls_failure_reason(error.reason)
        elif isinstance(error.reason, TimeoutError):
            reason = "Истекло время ожидания ответа."
        else:
            reason = "Ошибка сетевого соединения с сервером подписки."
        raise SubscriptionError(reason) from None
    except ssl.SSLError as error:
        raise SubscriptionError(tls_failure_reason(error)) from None
    except TimeoutError:
        raise SubscriptionError("Истекло время ожидания ответа.") from None


def xray_command(binary, check=False):
    # The trailing colon is required by the documented Xray STDIN loader.
    return [binary, "run"] + (["-test"] if check else []) + ["-config", "stdin:"]


def xray_error_category(output):
    # Never print raw Xray output: it may include server names or credentials.
    text = output.decode("utf-8", errors="replace").lower()
    categories = (
        (("address already in use", "bind: address", "failed to listen"), "Не удалось открыть локальный порт."),
        (("permission denied", "operation not permitted"), "Недостаточно прав для запуска или открытия порта."),
        (("unknown flag", "flag provided but not defined"), "Версия Xray не поддерживает параметры запуска."),
        (("invalid public key", "invalid password", "invalid shortid", "invalid short id"), "Некорректные параметры REALITY."),
        (("failed to build", "failed to load config", "failed to parse", "invalid config"), "Ядро отклонило конфигурацию."),
    )
    for patterns, message in categories:
        if any(pattern in text for pattern in patterns):
            return message
    return "Ядро завершилось с ошибкой. Подробный вывод скрыт для защиты ключей."


def validate_xray_config(binary, config):
    result = subprocess.run(xray_command(binary, check=True), input=config,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            timeout=25, check=False)
    if result.returncode:
        raise SubscriptionError(f"Проверка Xray (код {result.returncode}): " + xray_error_category(result.stdout))


def check_port_available(port):
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.bind(("127.0.0.1", port))
    except OSError:
        raise SubscriptionError(f"Локальный порт {port} занят или недоступен.") from None


def wait_for_listener(child, port, timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if child.poll() is not None:
            return False
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.settimeout(0.2)
            if probe.connect_ex(("127.0.0.1", port)) == 0:
                return child.poll() is None
        time.sleep(0.1)
    return False


def drain_xray_output(stream, buffer):
    # Keep only a bounded tail in memory, even during long-running sessions.
    while True:
        chunk = stream.read1(4096)
        if not chunk:
            return
        buffer.extend(chunk)
        if len(buffer) > 32768:
            del buffer[:-32768]


def main():
    parser = argparse.ArgumentParser(description="Независимый локальный Xray для Smotri")
    parser.add_argument("--file", help="Локальный файл подписки или экспорт JSON")
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--inspect", action="store_true", help="Только безопасная диагностика импорта, без запуска Xray")
    modes.add_argument("--check-config", action="store_true", help="Импорт и проверка конфигурации установленным Xray, без запуска прокси")
    args = parser.parse_args()
    try:
        nodes, kind, stats = inspect_subscription(read_subscription(args.file))
        print_import_report(kind, stats)
    except SubscriptionError as error:
        print("Импорт: " + str(error), file=sys.stderr)
        return 2
    except (OSError, ValueError):
        print("Импорт: не удалось прочитать файл или обработать введённый адрес.", file=sys.stderr)
        return 2
    except Exception:
        print("Импорт: непредвиденная ошибка обработки. Конфиденциальные данные не выводятся.", file=sys.stderr)
        return 2
    if not nodes:
        print("Подходящие серверы не найдены. Поддерживаются именованные VLESS TCP/RAW REALITY профили. Для защищённой подписки нужен разрешённый экспорт.", file=sys.stderr)
        return 2
    if args.inspect:
        return 0
    binary = shutil.which("xray")
    if not binary:
        print("Установи Xray: brew install xray", file=sys.stderr)
        return 2
    config = json.dumps(make_config(nodes), ensure_ascii=False).encode("utf-8")
    child = None
    reader = None
    output = bytearray()
    try:
        validate_xray_config(binary, config)
        print("Проверка конфигурации Xray: успешно.", flush=True)
        if args.check_config:
            return 0
        check_port_available(PORT)
        child = subprocess.Popen(xray_command(binary), stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        reader = threading.Thread(target=drain_xray_output, args=(child.stdout, output), daemon=True)
        reader.start()
        child.stdin.write(config)
        child.stdin.close()
        if not wait_for_listener(child, PORT):
            if child.poll() is not None:
                reader.join(timeout=1)
                print(f"Xray (код {child.returncode}): " + xray_error_category(bytes(output)), file=sys.stderr)
            else:
                print("Xray не открыл локальный порт за 8 секунд.", file=sys.stderr)
            return 2
        print(f"Xray запущен. Локальный HTTP 127.0.0.1:{PORT}.", flush=True)
        print("Остановить помощник: Ctrl+C. Подписку заново загрузит следующий запуск.", flush=True)
        status = child.wait()
        reader.join(timeout=1)
        if status:
            print(f"Xray (код {status}): " + xray_error_category(bytes(output)), file=sys.stderr)
        return status
    except KeyboardInterrupt:
        return 0
    except SubscriptionError as error:
        print(str(error), file=sys.stderr)
        return 2
    except subprocess.TimeoutExpired:
        print("Проверка конфигурации Xray превысила время ожидания.", file=sys.stderr)
        return 2
    except OSError:
        print("Не удалось запустить Xray или передать конфигурацию.", file=sys.stderr)
        return 2
    finally:
        if child is not None and child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=3)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
        if reader is not None:
            reader.join(timeout=1)


if __name__ == "__main__":
    raise SystemExit(main())
