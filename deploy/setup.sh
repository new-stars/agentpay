#!/usr/bin/env bash
# AgentPay backend: set up a fresh Linux server in one go.
#
#   curl -fsSL https://raw.githubusercontent.com/new-stars/agentpay/master/deploy/setup.sh | bash
#
# It installs Docker if needed, downloads the code, asks three questions, writes the settings, starts the
# backend with an HTTPS front door, and waits until it is healthy. Run it again later to update (your settings are kept).
# You can read this file first; it does nothing hidden and sends nothing anywhere except to download Docker and the code.
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/new-stars/agentpay.git}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/agentpay}"
COMPOSE_UP_ARGS="${COMPOSE_UP_ARGS:---build}"

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
note() { printf '%s\n' "$*"; }
fail() { printf '\n\033[31mStopped: %s\033[0m\n' "$*" >&2; exit 1; }

# ask VAR "question" "default": uses a value already in the environment, otherwise asks on the terminal.
ask() {
  local var="$1" q="$2" def="${3:-}"
  local val="${!var:-}"
  if [ -z "$val" ]; then
    if [ -r /dev/tty ]; then read -r -p "$q ${def:+[$def] }" val </dev/tty || true; fi
    val="${val:-$def}"
  fi
  printf -v "$var" '%s' "$val"
}

[ "$(uname -s)" = "Linux" ] || fail "this script is for Linux servers."

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 && SUDO="sudo" || note "(not root and no sudo: installing software may fail)"
fi

# ── Docker ─────────────────────────────────────────────────────
if ! command -v docker >/dev/null 2>&1; then
  say "Installing Docker (official installer from get.docker.com)"
  command -v curl >/dev/null 2>&1 || fail "curl is needed. Install it, then run this again."
  curl -fsSL https://get.docker.com | $SUDO sh
fi
DOCKER="docker"
docker info >/dev/null 2>&1 || DOCKER="$SUDO docker"
$DOCKER info >/dev/null 2>&1 || fail "Docker is installed but not running or not allowed for this user."
$DOCKER compose version >/dev/null 2>&1 || fail "the 'docker compose' command is missing. Install the Docker Compose plugin and run this again."

# ── Code ───────────────────────────────────────────────────────
if ! command -v git >/dev/null 2>&1; then
  say "Installing git"
  { $SUDO apt-get update -qq && $SUDO apt-get install -y -qq git; } || $SUDO dnf install -y git || $SUDO yum install -y git || fail "could not install git."
fi
if [ -d "$INSTALL_DIR/.git" ]; then
  say "Updating the code in $INSTALL_DIR"
  git -C "$INSTALL_DIR" pull --ff-only
else
  say "Downloading the code to $INSTALL_DIR"
  git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
fi
cd "$INSTALL_DIR/deploy"

# ── Settings (only the first time) ─────────────────────────────
NEW_TOKEN=""
if [ -f backend.env ]; then
  say "Keeping your existing settings (deploy/backend.env)"
else
  say "Three questions"
  PUBLIC_IP="$(curl -fsS -m 5 https://api.ipify.org 2>/dev/null || true)"
  DEFAULT_DOMAIN=""
  [ -n "$PUBLIC_IP" ] && DEFAULT_DOMAIN="$(printf '%s' "$PUBLIC_IP" | tr . -).sslip.io"
  note "1) A web address for the backend. If you have a domain, point an A record at this server first and type it here."
  if [ -n "$DEFAULT_DOMAIN" ]; then
    note "   If not, press Enter to use $DEFAULT_DOMAIN, a free name that already points at this server."
  else
    note "   (This server's public address could not be detected, so a name has to be typed.)"
  fi
  ask API_DOMAIN "   Address:" "$DEFAULT_DOMAIN"
  [ -n "$API_DOMAIN" ] || fail "an address is needed for HTTPS."
  printf '%s' "$API_DOMAIN" | grep -Eq '^(:[0-9]+|[A-Za-z0-9.-]+)$' || fail "that address does not look right: $API_DOMAIN"
  note ""
  note "2) YOUR wallet address that receives the money (starts with 0x, 42 characters)."
  note "   Leave empty to start without one: the backend will then refuse real payments."
  ask PAYOUT "   Wallet address:" ""
  if [ -n "$PAYOUT" ]; then printf '%s' "$PAYOUT" | grep -Eq '^0x[0-9a-fA-F]{40}$' || fail "that is not a wallet address: $PAYOUT"; fi
  note ""
  note "3) The web address of the page that will use this backend (for example https://my-site.vercel.app)."
  ask PAGE_ORIGIN "   Page address (Enter to skip):" ""
  if [ -n "$PAGE_ORIGIN" ]; then printf '%s' "$PAGE_ORIGIN" | grep -Eq '^https?://[A-Za-z0-9._:-]+$' || fail "that does not look like a web address (no path, no trailing slash): $PAGE_ORIGIN"; fi

  NEW_TOKEN="$(openssl rand -hex 32 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  SCHEME="https"; case "$API_DOMAIN" in :*) SCHEME="http"; SITE="http://localhost${HTTP_PORT:+:$HTTP_PORT}";; *) SITE="https://$API_DOMAIN";; esac
  umask 077
  {
    echo "VITE_SELLER_ADDRESS=$PAYOUT"
    echo "ADMIN_TOKEN=$NEW_TOKEN"
    echo "PUBLIC_SITE_URL=$SITE"
    echo "ALLOWED_ORIGINS=$PAGE_ORIGIN"
    echo "DEMO_MODE=on"
    echo "CREDIT_POOL_USDC="
  } > backend.env
  {
    echo "API_DOMAIN=$API_DOMAIN"
    [ -n "${HTTP_PORT:-}" ] && echo "HTTP_PORT=$HTTP_PORT"
    [ -n "${HTTPS_PORT:-}" ] && echo "HTTPS_PORT=$HTTPS_PORT"
  } > .env
fi

# ── Start ──────────────────────────────────────────────────────
say "Starting the backend (the first build takes a few minutes)"
$DOCKER compose up -d $COMPOSE_UP_ARGS

say "Waiting for it to be healthy"
CID="$($DOCKER compose ps -q backend)"
STATUS="starting"
for _ in $(seq 1 40); do
  STATUS="$($DOCKER inspect --format '{{.State.Health.Status}}' "$CID" 2>/dev/null || echo unknown)"
  [ "$STATUS" = "healthy" ] && break
  sleep 3
done
[ "$STATUS" = "healthy" ] || { $DOCKER compose logs --tail 30 backend || true; fail "the backend did not become healthy. The last log lines are above."; }

DOMAIN_NOW="$(sed -n 's/^API_DOMAIN=//p' .env)"
say "The backend is running."
if [ -n "$NEW_TOKEN" ]; then
  note ""
  note "Your admin token (save it somewhere safe; it is shown only now. It is also in $INSTALL_DIR/deploy/backend.env, readable only by you):"
  note "  $NEW_TOKEN"
fi
note ""
note "Still to do:"
note "  1. Open ports 80 and 443 in your cloud provider's firewall / security group."
note "  2. Wait a minute for the HTTPS certificate, then open:  https://$DOMAIN_NOW/health"
note "     It should show: {\"status\":\"ok\", ...}"
note "  3. Send that address (https://$DOMAIN_NOW) to your assistant so the page can be connected to it."
note ""
note "Update later:  bash $INSTALL_DIR/deploy/setup.sh"
note "Stop:          cd $INSTALL_DIR/deploy && docker compose stop"
