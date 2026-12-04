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
        self.assertEqual(config["routing"]["rules"][0]["domain"], list(module.PROVIDER_DOMAINS))
        self.assertIn("full:api.yani.tv", module.PROVIDER_DOMAINS)
        self.assertIn("domain:animego.org", module.PROVIDER_DOMAINS)
        self.assertIn("domain:animego.me", module.PROVIDER_DOMAINS)
        self.assertIn("full:plapi.cdnvideohub.com", module.PROVIDER_DOMAINS)
        self.assertEqual(config["routing"]["rules"][1]["outboundTag"], "blocked")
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

    def test_tls_context_keeps_certificate_and_hostname_verification(self):
        import ssl
        from unittest.mock import patch
        with patch.object(module.sys, "platform", "linux"):
            context, source = module.subscription_tls_context()
        self.assertEqual(source, "Python CA store")
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertTrue(context.check_hostname)

    def test_macos_tls_uses_system_store_when_available(self):
        import ssl
        import types
        from unittest.mock import patch
        fake = types.SimpleNamespace(SSLContext=lambda protocol: ssl.SSLContext(protocol))
        with patch.object(module.sys, "platform", "darwin"), patch.dict(module.sys.modules, {"truststore": fake}):
            context, source = module.subscription_tls_context()
        self.assertEqual(source, "macOS system trust")
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertTrue(context.check_hostname)

    def test_tls_diagnostic_does_not_expose_exception_text(self):
        import ssl
        error = ssl.SSLCertVerificationError("private subscription secret")
        error.verify_code = 20
        result = module.tls_failure_reason(error)
        self.assertIn("20", result)
        self.assertNotIn("private", result)
        self.assertNotIn("secret", module.tls_failure_reason(ssl.SSLError("secret")))

    def test_base64_standard_and_urlsafe_without_warnings(self):
        import warnings
        payload = uri("Germany \U0001f1e9\U0001f1ea").encode()
        with warnings.catch_warnings():
            warnings.simplefilter("error", DeprecationWarning)
            for encoded in [base64.b64encode(payload), base64.urlsafe_b64encode(payload).rstrip(b"=")]:
                self.assertEqual(len(module.parse_subscription(encoded)), 1)

    def test_xray_stdin_command_and_validation(self):
        from unittest.mock import patch
        import subprocess
        self.assertEqual(module.xray_command("xray"), ["xray", "run", "-config", "stdin:"])
        config = b'{"synthetic":true}'
        with patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, b"OK")) as run:
            module.validate_xray_config("xray", config)
        self.assertEqual(run.call_args.args[0], ["xray", "run", "-test", "-config", "stdin:"])
        self.assertEqual(run.call_args.kwargs["input"], config)
        with patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 23, b"failed to load config: private-secret")):
            with self.assertRaises(module.SubscriptionError) as err:
                module.validate_xray_config("xray", config)
        self.assertIn("23", str(err.exception))
        self.assertNotIn("private-secret", str(err.exception))

    def test_port_preflight_detects_conflict(self):
        import socket
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            with self.assertRaises(module.SubscriptionError):
                module.check_port_available(listener.getsockname()[1])

    def test_real_xray_config_validation_when_installed(self):
        import shutil
        binary = shutil.which("xray")
        if not binary:
            self.skipTest("Xray binary unavailable")
        # Synthetic public key and reserved domain, no real provider or network use.
        key = base64.urlsafe_b64encode(bytes(range(1, 33))).decode().rstrip("=")
        node = module.from_uri(uri("Test").replace("pbk=synthetic", "pbk=" + key))
        config = json.dumps(module.make_config([node])).encode()
        module.validate_xray_config(binary, config)

    def test_no_unknown_profiles_and_no_direct_fallback(self):
        self.assertEqual(module.parse_subscription(uri("").encode()), [])
        with self.assertRaises(ValueError):
            module.make_config([])
        self.assertEqual(module.parse_subscription(b"happ://crypt4/opaque"), [])

if __name__ == "__main__":
    unittest.main()
