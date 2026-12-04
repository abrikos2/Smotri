import base64
import importlib.util
import json
import unittest
from pathlib import Path
from urllib.parse import quote

spec = importlib.util.spec_from_file_location("smotri_xray", Path(__file__).with_name("smotri-xray.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

def uri(name, host="example.test"):
    return "vless://00000000-0000-4000-8000-000000000001@" + host + ":443?security=reality&type=tcp&fp=chrome&sni=example.test&pbk=synthetic#" + quote(name)

class ImportTests(unittest.TestCase):
    def test_base64_filters_white_lists_and_auto_profiles(self):
        names = ["Германия", "🇷🇺 БЕЛЫЕ-СПИСКИ", "Белый список", "White List", "Авто выбор", "Польша"]
        payload = base64.b64encode("\n".join(uri(name, f"node{i}.example.test") for i, name in enumerate(names)).encode())
        nodes = module.parse_subscription(payload)
        self.assertEqual(len(nodes), 2)
        config = module.make_config(nodes)
        self.assertEqual(config["inbounds"][0]["listen"], "127.0.0.1")
        self.assertEqual(config["inbounds"][0]["port"], 17809)
        self.assertEqual(config["routing"]["balancers"][0]["strategy"]["type"], "leastPing")
        self.assertEqual(config["routing"]["balancers"][0]["fallbackTag"], "blocked")
        self.assertEqual(config["routing"]["rules"][0]["domain"], ["full:api.anilibria.app"])
        self.assertEqual(len(config["outbounds"]), 3)

    def test_json_import_does_not_copy_unknown_inbounds_or_aggregate(self):
        source = module.from_uri(uri("Test"))
        good = {"remarks": "Польша", "outbounds": [source], "inbounds": [{"listen": "0.0.0.0"}]}
        blocked = dict(good, remarks="Белые списки")
        ambiguous = dict(good, remarks="Авто выбор")
        unnamed = {"outbounds": [source]}
        nodes = module.parse_subscription(json.dumps([good, blocked, ambiguous, unnamed]).encode())
        self.assertEqual(len(nodes), 1)
        self.assertNotIn("inbounds", nodes[0])
        self.assertEqual(module.make_config(nodes)["inbounds"][0]["listen"], "127.0.0.1")

    def test_import_report_and_wrapped_json(self):
        source = module.from_uri(uri("Test"))
        good = {"title": "Польша", "config": {"outbounds": [source]}}
        excluded = dict(good, title="Авто выбор белые списки")
        traffic = dict(good, title="Осталось трафика: 60 GiB")
        inner_excluded = dict(good, config={"remarks": "Белый список 8a", "outbounds": [source]})
        unknown = {"config": {"outbounds": [source]}}
        unsupported = {"name": "Other", "outbounds": []}
        payload = json.dumps({"data": {"profiles": [good, excluded, traffic, inner_excluded, unknown, unsupported]}}).encode()
        nodes, kind, stats = module.inspect_subscription(payload)
        self.assertEqual(kind, "json")
        self.assertEqual(len(nodes), 1)
        self.assertEqual(stats["entries"], 6)
        self.assertEqual(stats["excluded"], 3)
        self.assertEqual(stats["unnamed"], 1)
        self.assertEqual(stats["unsupported"], 1)

    def test_response_types_and_mixed_uri_list(self):
        for data, kind in [(b"<html>secret</html>", "html"),
                           (b"happ://crypt4/private", "happ-link"),
                           (b"{broken", "invalid-json"),
                           (b"", "empty"),
                           (base64.b64encode(b"happ://crypt4/private"), "base64/happ-link")]:
            nodes, actual, _ = module.inspect_subscription(data)
            self.assertEqual(actual, kind)
            self.assertEqual(nodes, [])
        payload = ("# comment\nvmess://ignored\n" + uri("Germany")).encode()
        nodes, kind, stats = module.inspect_subscription(payload)
        self.assertEqual(kind, "uri-list")
        self.assertEqual(stats["unsupported"], 1)
        self.assertEqual(len(nodes), 1)

    def test_redirect_policy(self):
        from urllib.request import Request
        handler = module.SameOriginRedirect()
        req = Request("https://example.test/private")
        with self.assertRaises(module.SubscriptionError):
            handler.redirect_request(req, None, 302, "", {}, "https://other.test/private")
        with self.assertRaises(module.SubscriptionError):
            handler.redirect_request(req, None, 302, "", {}, "http://example.test/private")
        redirected = handler.redirect_request(req, None, 302, "", {}, "https://example.test/new")
        self.assertEqual(redirected.full_url, "https://example.test/new")

    def test_no_unknown_profiles_and_no_direct_fallback(self):
        self.assertEqual(module.parse_subscription(uri("").encode()), [])
        with self.assertRaises(ValueError):
            module.make_config([])
        self.assertEqual(module.parse_subscription(b"happ://crypt4/opaque"), [])

if __name__ == "__main__":
    unittest.main()
