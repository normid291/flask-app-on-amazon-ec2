#!/bin/bash
# Startup script for Ubuntu 22.04 on EC2.
#
# Paste this into the EC2 launch wizard under Advanced details, or let
# deploy.sh pass it as user data. It installs the Flask app, puts nginx in
# front of it on port 80, and starts everything as a systemd service.
#
# The app.py written below is the same application as app.py in this repo,
# which you can run locally. Keep the two in step if you change one.
set -euo pipefail
exec > >(tee -a /var/log/setup.log) 2>&1

echo "=== setup started $(date -u) ==="

export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y python3 python3-venv python3-pip nginx curl unattended-upgrades

# Application directory and virtual environment. The app runs as www-data,
# never as root, and binds to 8080 so it needs no privileged port.
mkdir -p /opt/webapp
cd /opt/webapp
python3 -m venv venv
./venv/bin/pip install --quiet --upgrade pip
./venv/bin/pip install --quiet Flask==2.3.3 Werkzeug==2.3.7

cat > /opt/webapp/app.py << 'APPEOF'
from flask import Flask, jsonify, render_template_string
import socket
import urllib.request
from datetime import datetime, timezone

app = Flask(__name__)

IMDS = "http://169.254.169.254/latest"


def metadata_token():
    try:
        req = urllib.request.Request(
            f"{IMDS}/api/token",
            method="PUT",
            headers={"X-aws-ec2-metadata-token-ttl-seconds": "60"},
        )
        return urllib.request.urlopen(req, timeout=1).read().decode()
    except Exception:
        return None


def metadata(path, token):
    if not token:
        return None
    try:
        req = urllib.request.Request(f"{IMDS}/{path}", headers={"X-aws-ec2-metadata-token": token})
        return urllib.request.urlopen(req, timeout=1).read().decode()
    except Exception:
        return None


def host_address():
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
  body { margin: 0; min-height: 100vh; display: grid; place-items: center;
         padding: 2rem 1rem; font-family: system-ui, sans-serif;
         background: #0f1729; color: #e8eefc; }
  main { width: min(46rem, 100%); background: #fff; color: #1b2333;
         border-radius: 18px; padding: 2rem;
         box-shadow: 0 24px 60px rgba(3, 8, 20, 0.45); }
  h1 { margin: 0 0 0.25rem; font-size: 1.5rem; }
  .status { display: inline-block; margin-bottom: 1.5rem; padding: 0.35rem 0.8rem;
            border-radius: 999px; background: #e7f8ee; color: #11673c;
            font-size: 0.85rem; font-weight: 600; }
  dl { display: grid; grid-template-columns: 11rem 1fr; gap: 0.85rem 1rem; margin: 0; }
  dt { color: #5b6880; font-size: 0.9rem; }
  dd { margin: 0; font-weight: 600; overflow-wrap: anywhere; }
  footer { margin-top: 1.75rem; padding-top: 1rem; border-top: 1px solid #e6eaf2;
           color: #6b7891; font-size: 0.8rem; }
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
    app.run(host="0.0.0.0", port=8080)
APPEOF

chown -R www-data:www-data /opt/webapp

# nginx takes port 80 and proxies to the app on 8080.
cat > /etc/nginx/sites-available/webapp << 'NGINXEOF'
server {
    listen 80;
    server_name _;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

    location /health {
        proxy_pass http://127.0.0.1:8080/health;
    }
}
NGINXEOF

ln -sf /etc/nginx/sites-available/webapp /etc/nginx/sites-enabled/webapp
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx
systemctl restart nginx

cat > /etc/systemd/system/webapp.service << 'SERVICEEOF'
[Unit]
Description=Flask status application
After=network.target

[Service]
Type=simple
User=www-data
Group=www-data
WorkingDirectory=/opt/webapp
ExecStart=/opt/webapp/venv/bin/python /opt/webapp/app.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
SERVICEEOF

systemctl daemon-reload
systemctl enable webapp.service
systemctl restart webapp.service

# Firewall. Allow the rules first so enabling never locks the box out.
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

# Automatic security updates.
dpkg-reconfigure -plow unattended-upgrades || true

echo "=== setup finished $(date -u) ==="
