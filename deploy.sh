#!/usr/bin/env bash
# Rescue one-shot deploy for Ubuntu VPS (24.04 recommended; 18.04 fallback).
# Usage (as root):  bash deploy.sh
# Or after pushing to GitHub:
#   curl -fsSL https://raw.githubusercontent.com/nltdat/Rescue/main/deploy.sh | bash
set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: run this script as root." >&2
  exit 1
fi

. /etc/os-release 2>/dev/null || true
CODENAME="${VERSION_CODENAME:-unknown}"
echo "Detected OS: ${PRETTY_NAME:-unknown} (codename: $CODENAME)"

# Kill any desktop session leftovers that trigger D-Bus credential errors.
unset DISPLAY DBUS_SESSION_BUS_ADDRESS || true
export DOCKER_CONFIG=/root/.docker

echo "==> 1/6 Purging old Docker / Docker Desktop leftovers"
systemctl stop docker docker.socket containerd 2>/dev/null || true
systemctl disable docker docker.socket containerd 2>/dev/null || true
pkill -f dockerd 2>/dev/null || true
pkill -f containerd 2>/dev/null || true
apt-get purge -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin \
  docker-compose-plugin docker-compose docker docker-desktop docker-engine runc \
  2>/dev/null || true
apt-get autoremove -y 2>/dev/null || true
rm -rf /var/lib/docker /var/lib/containerd /root/.docker /etc/docker \
  /usr/local/lib/docker/cli-plugins /opt/docker-desktop \
  /usr/libexec/docker/cli-plugins
rm -f /usr/bin/docker /usr/bin/dockerd /usr/bin/docker-* \
  /usr/local/bin/docker* /usr/local/bin/docker-credential-* \
  /usr/bin/docker-credential-*

echo "==> 2/6 Installing base tools"
apt-get update || true
apt-get install -y curl ca-certificates git openssl || \
  apt-get install -y --fix-missing curl ca-certificates git openssl || true
command -v curl >/dev/null || { echo "ERROR: curl is required and could not be installed." >&2; exit 1; }
command -v git >/dev/null || { echo "ERROR: git is required and could not be installed." >&2; exit 1; }
command -v openssl >/dev/null || { echo "ERROR: openssl is required and could not be installed." >&2; exit 1; }

if [[ "$CODENAME" == "noble" || "$CODENAME" == "jammy" || "$CODENAME" == "focal" ]]; then
  echo "==> 3/6 Installing Docker CE from official repo ($CODENAME)"
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${CODENAME} stable" \
    | tee /etc/apt/sources.list.d/docker.list > /dev/null
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl daemon-reload
  systemctl enable --now docker
else
  echo "==> 3/6 Installing Docker 24.0.7 static binary (no docker-ce apt package for $CODENAME)"
  cd /tmp
  curl -fsSL https://download.docker.com/linux/static/stable/x86_64/docker-24.0.7.tgz -o docker.tgz
  tar -xzf docker.tgz
  install -m 0755 docker/docker docker/dockerd docker/containerd-shim-runc-v2 \
    docker/runc docker/docker-init docker/docker-proxy /usr/bin/
  rm -rf /tmp/docker /tmp/docker.tgz
  mkdir -p /usr/local/lib/docker/cli-plugins
  curl -fsSL https://github.com/docker/compose/releases/download/v2.29.7/docker-compose-linux-x86_64 \
    -o /usr/local/lib/docker/cli-plugins/docker-compose
  chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

  echo "==> 4/6 Creating Docker systemd service"
  cat > /etc/systemd/system/docker.service <<'UNIT'
[Unit]
Description=Docker Application Container Engine
After=network.target

[Service]
Type=notify
ExecStart=/usr/bin/dockerd
ExecReload=/bin/kill -s HUP $MAINPID
Restart=always
RestartSec=2
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable --now docker
fi

# Clean Docker client config: no credential helpers, no D-Bus secretservice.
rm -rf /root/.docker
mkdir -p /root/.docker
printf '{\n  "auths": {}\n}\n' > /root/.docker/config.json

echo "==> 5/6 Verifying Docker (pull must succeed without D-Bus errors)"
docker --version
docker compose version
docker pull postgres:15

echo "==> 6/6 Cloning / updating repo and starting the stack"
APP_DIR=/app/Rescue
if [[ ! -d "$APP_DIR/.git" ]]; then
  git clone https://github.com/nltdat/Rescue.git "$APP_DIR"
else
  git -C "$APP_DIR" pull --ff-only
fi
cd "$APP_DIR"

if [[ ! -f .env ]]; then
  cp .env.example .env
  DJANGO_SECRET_KEY="$(openssl rand -hex 32)"
  DB_PASS="$(openssl rand -hex 16)"
  MINIO_SECRET="$(openssl rand -hex 16)"
  SERVER_IP="$(curl -s --max-time 5 ifconfig.me || hostname -I | awk '{print $1}')"
  sed -i "s|^DJANGO_SECRET_KEY=.*|DJANGO_SECRET_KEY=${DJANGO_SECRET_KEY}|" .env
  sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${DB_PASS}|" .env
  sed -i "s|^DB_PASSWORD=.*|DB_PASSWORD=${DB_PASS}|" .env
  sed -i "s|^MINIO_SECRET_KEY=.*|MINIO_SECRET_KEY=${MINIO_SECRET}|" .env
  sed -i "s|^MINIO_PUBLIC_ENDPOINT=.*|MINIO_PUBLIC_ENDPOINT=${SERVER_IP}:9000|" .env
  echo "Generated .env with random secrets. Server IP detected: ${SERVER_IP}"
else
  echo ".env already exists, leaving it untouched."
fi

docker compose up -d --build
docker compose ps

echo
echo "Done. Check the API at: http://<YOUR_SERVER_IP>/api/docs/"
echo "If a service is Restarting, run: docker compose logs --tail=50 web"
