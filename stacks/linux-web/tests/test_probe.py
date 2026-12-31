"""The probe against a load balancer made up on this machine: no AWS account, no network.

A certificate of the shape the stack makes (self-signed, not an authority, for one name) is made
with openssl, or taken from LINUX_WEB_TEST_CERTIFICATE and LINUX_WEB_TEST_KEY. Run it with:

    python3 -m unittest discover -s stacks/linux-web/tests -p 'test_*.py'
"""

import http.server
import importlib.util
import json
import os
import pathlib
import ssl
import subprocess
import tempfile
import threading
import unittest

NAME = "web.libredevops.internal"
FILES = pathlib.Path(__file__).resolve().parent.parent / "files"

spec = importlib.util.spec_from_file_location("probe", FILES / "probe.py")
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class Page(http.server.BaseHTTPRequestHandler):
    """Answers as an instance behind the load balancer does."""

    status = 200

    def do_GET(self):
        body = json.dumps({"greeting": "Hello", "instance": "i-0123456789abcdef0", "zone": "eu-west-2a"}).encode()
        self.send_response(self.status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Redirect(http.server.BaseHTTPRequestHandler):
    """Answers as the listener on port 80 does."""

    def do_GET(self):
        self.send_response(301)
        self.send_header("Location", f"https://{self.headers['Host']}:443{self.path}")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


def certificate(folder, name):
    """A self-signed certificate for name, with the extensions tls_self_signed_cert gives one."""
    given = os.environ.get("LINUX_WEB_TEST_CERTIFICATE"), os.environ.get("LINUX_WEB_TEST_KEY")
    if all(given) and name == NAME:
        return given
    cert, key = os.path.join(folder, f"{name}.pem"), os.path.join(folder, f"{name}.key")
    subprocess.run(
        [
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
            "-subj", f"/CN={name}", "-keyout", key, "-out", cert,
            "-addext", f"subjectAltName=DNS:{name}",
            "-addext", "basicConstraints=critical,CA:FALSE",
            "-addext", "keyUsage=critical,digitalSignature,keyEncipherment",
            "-addext", "extendedKeyUsage=serverAuth",
        ],
        check=True,
        capture_output=True,
    )
    return cert, key


class ProbeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        cls.cert, key = certificate(cls.folder.name, NAME)
        cls.other, _ = certificate(cls.folder.name, "other.libredevops.internal")

        cls.https = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(cls.cert, key)
        cls.https.socket = tls.wrap_socket(cls.https.socket, server_side=True)
        cls.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Redirect)
        for server in (cls.https, cls.http):
            threading.Thread(target=server.serve_forever, daemon=True).start()

        probe.HTTPS_PORT = cls.https.server_address[1]
        probe.HTTP_PORT = cls.http.server_address[1]
        probe.TIMEOUT = 2

    @classmethod
    def tearDownClass(cls):
        for server in (cls.https, cls.http):
            server.shutdown()
            server.server_close()
        cls.folder.cleanup()

    def setUp(self):
        Page.status = 200
        os.environ["TARGET_HOST"] = "127.0.0.1"
        os.environ["SERVER_NAME"] = NAME
        os.environ["CA_CERTIFICATE"] = pathlib.Path(self.cert).read_text()

    def test_page_and_redirect(self):
        result = probe.handler({}, None)
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["https"]["statuses"], [200])
        self.assertEqual(result["https"]["instances"], ["i-0123456789abcdef0"])
        self.assertEqual(result["https"]["zones"], ["eu-west-2a"])
        self.assertEqual(result["https"]["greetings"], ["Hello"])
        self.assertIn(result["https"]["tls"], (["TLSv1.3"], ["TLSv1.2"]))
        self.assertEqual(result["http"]["status"], 301)
        self.assertTrue(result["http"]["location"].startswith("https://"))

    def test_another_certificate_is_not_trusted(self):
        os.environ["CA_CERTIFICATE"] = pathlib.Path(self.other).read_text()
        result = probe.handler({}, None)
        self.assertFalse(result["ok"])
        self.assertIn("SSLCertVerificationError", result["error"])

    def test_another_name_is_refused(self):
        os.environ["SERVER_NAME"] = "other.libredevops.internal"
        result = probe.handler({}, None)
        self.assertFalse(result["ok"])
        self.assertIn("SSLCertVerificationError", result["error"])

    def test_without_a_certificate_the_public_authorities_decide(self):
        os.environ["CA_CERTIFICATE"] = ""
        result = probe.handler({}, None)
        self.assertFalse(result["ok"])
        self.assertIn("SSLCertVerificationError", result["error"])

    def test_an_unwell_page_is_not_ok(self):
        Page.status = 503
        result = probe.handler({}, None)
        self.assertFalse(result["ok"])
        self.assertEqual(result["https"]["statuses"], [503])

    def test_nothing_listening_is_an_error(self):
        os.environ["TARGET_HOST"] = "127.0.0.2"
        result = probe.handler({}, None)
        self.assertFalse(result["ok"])
        self.assertIn("error", result)


if __name__ == "__main__":
    unittest.main()
