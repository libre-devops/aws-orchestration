"""Asks the load balancer of the web service for its page, from inside the VPC.

It returns what it saw: the status and the TLS version of each request over HTTPS, the instances
that answered, and where a request over plain HTTP was sent. Standard library only.
"""

import http.client
import json
import os
import socket
import ssl

HTTPS_PORT = 443
HTTP_PORT = 80
REQUESTS = 6
TIMEOUT = 5


def _tls():
    """Trusts the stack's own certificate and no other, or what Python trusts when there is none."""
    certificate = os.environ.get("CA_CERTIFICATE", "")
    if not certificate:
        return ssl.create_default_context()
    return ssl.create_default_context(cadata=certificate)


def _get(host, port, name, tls=None):
    """One GET of /status.json. The connection goes to host, and the request is for name."""
    with socket.create_connection((host, port), timeout=TIMEOUT) as plain:
        connection = tls.wrap_socket(plain, server_hostname=name) if tls else plain
        with connection:
            connection.sendall(f"GET /status.json HTTP/1.1\r\nHost: {name}\r\nConnection: close\r\n\r\n".encode())
            response = http.client.HTTPResponse(connection, method="GET")
            response.begin()
            body = response.read()
            version = connection.version() if tls else None
            return response.status, response.getheader("Location"), body, version


def handler(event, context):
    host = os.environ["TARGET_HOST"]
    name = os.environ["SERVER_NAME"]

    try:
        tls = _tls()
        pages = []
        for _ in range(REQUESTS):
            status, _, body, version = _get(host, HTTPS_PORT, name, tls)
            page = json.loads(body) if status == 200 else {}
            pages.append({"status": status, "tls": version, **page})
        redirect_status, location, _, _ = _get(host, HTTP_PORT, name)
    except (OSError, ValueError, http.client.HTTPException) as error:
        return {"ok": False, "error": f"{type(error).__name__}: {error}"}

    return {
        "ok": all(page["status"] == 200 for page in pages) and redirect_status == 301 and (location or "").startswith("https://"),
        "https": {
            "statuses": sorted({page["status"] for page in pages}),
            "tls": sorted({page["tls"] for page in pages}),
            "greetings": sorted({page.get("greeting", "") for page in pages}),
            "instances": sorted({page.get("instance", "") for page in pages}),
            "zones": sorted({page.get("zone", "") for page in pages}),
        },
        "http": {"status": redirect_status, "location": location},
    }
