#!/usr/bin/env python3
"""Status page for an EC2 host.

Reports the hostname, instance identity and current time so you can confirm
that a freshly launched instance is alive and serving traffic. The values come
from the instance metadata service where possible, with a local fallback so the
app also runs on a laptop.
"""

import socket
import urllib.request
from datetime import datetime, timezone

from flask import Flask, jsonify, render_template_string

app = Flask(__name__)

IMDS_ROOT = "http://169.254.169.254/latest"
IMDS_TIMEOUT = 1


def metadata_token():
    """Fetch one IMDSv2 session token, or None when not running on EC2."""
    try:
        request = urllib.request.Request(
            f"{IMDS_ROOT}/api/token",
            method="PUT",
            headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"},
        )
        return urllib.request.urlopen(request, timeout=IMDS_TIMEOUT).read().decode()
    except Exception:
        return None


def metadata(path, token):
    """Read a value from IMDSv2 using a token. Returns None off EC2.

    The token is fetched once per request rather than once per value, so a
    laptop that cannot reach the metadata service waits a single timeout
    instead of five.
    """
    if not token:
        return None
    try:
        request = urllib.request.Request(
            f"{IMDS_ROOT}/{path}",
            headers={"X-aws-ec2-metadata-token": token},
        )
        return urllib.request.urlopen(request, timeout=IMDS_TIMEOUT).read().decode()
    except Exception:
        return None


def host_address():
    """Private address of this host, without depending on name resolution."""
    try:
        return socket.gethostbyname(socket.gethostname())
    except OSError:
        return socket.gethostbyname("localhost")


PAGE = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>EC2 status</title>
<style>
  :root { color-scheme: light; }
  *, *::before, *::after { box-sizing: border-box; }
  body {
    margin: 0;
    min-height: 100vh;
    display: grid;
    place-items: center;
    padding: 2rem 1rem;
    font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
    background: #0f1729;
    color: #e8eefc;
  }
  main {
    width: min(46rem, 100%);
    background: #ffffff;
    color: #1b2333;
    border-radius: 18px;
    padding: 2rem;
    box-shadow: 0 24px 60px rgba(3, 8, 20, 0.45);
  }
  h1 {
    margin: 0 0 0.25rem;
    font-size: 1.5rem;
    letter-spacing: -0.01em;
  }
  .status {
    display: inline-flex;
    align-items: center;
    gap: 0.5rem;
    margin-bottom: 1.5rem;
    padding: 0.35rem 0.8rem;
    border-radius: 999px;
    background: #e7f8ee;
    color: #11673c;
    font-size: 0.85rem;
    font-weight: 600;
  }
  .status::before {
    content: "";
    width: 0.5rem;
    height: 0.5rem;
    border-radius: 50%;
    background: #1a9e5c;
  }
  dl {
    display: grid;
    grid-template-columns: 11rem 1fr;
    gap: 0.85rem 1rem;
    margin: 0;
  }
  dt { color: #5b6880; font-size: 0.9rem; }
  dd { margin: 0; font-weight: 600; overflow-wrap: anywhere; }
  footer {
    margin-top: 1.75rem;
    padding-top: 1rem;
    border-top: 1px solid #e6eaf2;
    color: #6b7891;
    font-size: 0.8rem;
  }
  @media (max-width: 34rem) {
    dl { grid-template-columns: 1fr; gap: 0.25rem; }
    dd { margin-bottom: 0.85rem; }
  }
</style>
</head>
<body>
<main>
  <h1>Linux server on EC2</h1>
  <p class="status">Healthy</p>
  <dl>
    <dt>Hostname</dt><dd>{{ hostname }}</dd>
    <dt>Instance ID</dt><dd>{{ instance_id }}</dd>
    <dt>Availability zone</dt><dd>{{ availability_zone }}</dd>
    <dt>Private address</dt><dd>{{ private_ip }}</dd>
    <dt>Public address</dt><dd>{{ public_ip }}</dd>
    <dt>Server time</dt><dd>{{ current_time }}</dd>
  </dl>
  <footer>Served by Flask behind nginx. Values refresh on every request.</footer>
</main>
</body>
</html>
"""


@app.route("/")
def home():
    token = metadata_token()
    return render_template_string(
        PAGE,
        hostname=socket.gethostname(),
        instance_id=metadata("meta-data/instance-id", token) or "not on EC2",
        availability_zone=metadata("meta-data/placement/availability-zone", token) or "unknown",
        private_ip=host_address(),
        public_ip=metadata("meta-data/public-ipv4", token) or "none",
        current_time=datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
    )


@app.route("/health")
def health():
    return jsonify(status="healthy"), 200


@app.route("/metrics")
def metrics():
    return jsonify(
        timestamp=datetime.now(timezone.utc).isoformat(),
        service="flask-app-on-amazon-ec2",
        hostname=socket.gethostname(),
    )


if __name__ == "__main__":
    # nginx listens on port 80 and proxies to this process, so the app itself
    # never needs root or a privileged port.
    app.run(host="0.0.0.0", port=8080)
