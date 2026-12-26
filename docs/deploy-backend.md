# Running the backend on a server

The page on Vercel, Netlify or Hugging Face is only files. The payment server, the seller marketplace and the credit pool need a machine that keeps a program running.

**Testnet only.** Nothing here has a mainnet setting.

## The easiest way: one pasted line

On a fresh Linux server (log in over SSH or the provider's web console):

```
curl -fsSL https://raw.githubusercontent.com/new-stars/agentpay/master/deploy/setup.sh | bash
```

It installs Docker if needed, downloads the code, asks three questions (the backend's web address, your payout wallet, your page's address), writes the settings with a freshly generated admin token, starts everything and waits until the backend is healthy. Run the same line later to update; your settings are kept. You can open `deploy/setup.sh` and read it first.

Before it works from the outside: open ports 80 and 443 in the provider's firewall or security group. If you have no domain, press Enter at the first question to use a free `<your-ip>.sslip.io` name that already points at the server (it is a shared public service, so the certificate may occasionally be refused; a domain of your own is more reliable). If the server is in mainland China, serving a website on ports 80 and 443 can require a filing with the authorities; a server in Hong Kong or Singapore avoids that.

The script was run end to end on a test machine (with the image already built, plain HTTP). It has not yet been run on a real server with a real certificate.

## The same thing by hand: one server, one command

You need: a Linux server with Docker and Docker Compose, a domain name whose DNS points at that server, and ports 80 and 443 open.

```
git clone https://github.com/new-stars/agentpay && cd agentpay/deploy
cp backend.env.example backend.env     # fill it in (your payout address, ADMIN_TOKEN, your addresses)
cp .env.example .env                   # put your backend's domain in API_DOMAIN
docker compose up -d --build
curl https://your-backend-domain/health
```

This starts two containers: the backend, and Caddy, which gets and renews the HTTPS certificate by itself. Only Caddy is reachable from the internet; the backend has no published port, so every request passes through the proxy. That is what makes `TRUST_PROXY_HEADER` (already set in the compose file) safe: the rate limits see the real visitor, and a visitor typing their own `X-Forwarded-For` gets nowhere.

Data lives in the `agentpay-data` volume. Update with `git pull && docker compose up -d --build`. Stop with `docker compose stop` (a normal stop saves the latest credit balances). Back the volume up.

## The platform way

Any platform that runs a Dockerfile works (Railway, Render, Fly.io and similar). Point it at this repo, use the same settings as below, **mount a persistent disk at `/app/server/data`**, set the health check path to `/health`, and run **exactly one instance**. If a proxy sits in front, set `TRUST_PROXY_HEADER` only when that proxy overwrites or appends the real visitor address as the last entry.

## What you need either way

- **A persistent disk** at `/app/server/data`. Without it, every redeploy erases the seller list, the payment ledger and the credit pool.
- **Exactly one instance.** The credit pool and the ledger live on that disk; two copies would oversell.
- HTTPS in front.

## Build and run by hand (without Compose)

```
docker build -t agentpay-backend .
docker run -d --name agentpay -p 3001:3001 \
  -v agentpay-data:/app/server/data \
  --env-file backend.env \
  agentpay-backend
```

Keep `backend.env` out of git. The image never contains settings or keys; they come from the platform's environment variables.

## Settings

| Variable | What to put |
|---|---|
| `VITE_SELLER_ADDRESS` | **Your own** payout address. (The name starts with `VITE_` for historical reasons.) If it is empty, the server refuses real payments instead of sending them to a dead address. |
| `DEMO_MODE` | `off` before any real money. While on, anyone can call paid routes for sample data. |
| `ADMIN_TOKEN` | A long random value. Turns on takedown, the refund list and the ledger export. Without it those do not exist. |
| `ALLOWED_ORIGINS` | The address of your page (comma-separated). Lets that site write to the backend from a browser. |
| `PUBLIC_SITE_URL` | This backend's own public https address. Key-recovery signatures are bound to it. |
| `TRUST_PROXY_HEADER` | Only when exactly one proxy sits in front, for example `x-forwarded-for`. The server reads the LAST entry of that header, which is the address your proxy saw. Without it, every visitor looks like the proxy and shares one rate-limit allowance. Do not set it if visitors can reach the backend without going through the proxy. |
| `CREDIT_POOL_USDC` | Optional. The total prepaid credit you can really deliver. Leave out to turn credit sales off. |

Everything else (limits, pacing, refund settings) is in the README table and has safe defaults.

## Connect the page

Build the page with `VITE_API_BASE=https://your-backend-address` and host it anywhere. The page asks the backend for `/health` once and shows a short notice if it cannot reach it.

## After it is up

1. `GET /health` returns `"status":"ok"` (the image also has a Docker health check).
2. From your own machine: `API_BASE=https://your-backend ADMIN_TOKEN=... bun run scripts/security-check.ts` (41 checks).
3. A small real payment with `scripts/buyer-bot.ts`, then `scripts/reconcile.ts` to compare the ledger with Circle.
4. Stop the container with a normal stop (SIGTERM) so the latest credit balances are saved. Back up the data disk.

## What was tested

The image built from this Dockerfile, started as a non-root user, answered from outside, passed the 41 security checks, all 11 services and the 24 prepaid-credit checks with real payments on Arc Testnet, stopped in under a second with exit code 0, and kept its data across a restart.

The two-container stack (backend plus Caddy) was also run locally: health through the proxy, a stop in 0.3 s and a clean restart, and the rate limit held when every request carried a different fake `X-Forwarded-For` (60 allowed, the rest refused).

Not tested: any specific cloud provider, real HTTPS certificates (the local test used plain HTTP), or running in more than one region. Building the image needs internet access for `bun install`.
