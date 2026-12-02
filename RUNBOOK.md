# WalletCore — Self-Hosted Linux Production Stack (Runbook)

Deploy the WalletCore Go API on a real Linux VM with production-grade ops:
Nginx + TLS, firewall, real host + app monitoring, alerts, and automated DB backups.

This is a **learning runbook** — every step says *what* you type and *why*. Do the steps
yourself on the VM; the files in this folder are the prepared pieces you'll drop in.

```
                         Internet
                            │  (443/80 only)
                     ┌──────▼───────┐
                     │    Nginx     │  TLS (Let's Encrypt), reverse proxy
                     │  :80 / :443  │
                     └──────┬───────┘
                            │ 127.0.0.1:8080
   ┌────────────────────────────────────────────────────────┐
   │ Linux VM (Ubuntu)            docker network             │
   │   ┌─────────┐   ┌───────────┐                            │
   │   │  api    │──▶│ postgres  │◀── pg_dump (cron, nightly) │
   │   │ :8080   │   │  :5432    │                            │
   │   └────┬────┘   └───────────┘                            │
   │        │ /metrics                                        │
   │   ┌────▼───────┐  ┌───────────────┐  ┌───────────┐       │
   │   │ Prometheus │◀─│ node-exporter │  │  Grafana  │       │
   │   │  :9090     │  │    :9100      │  │  :3000    │       │
   │   └────────────┘  └───────────────┘  └───────────┘       │
   │   (internal ports reached from laptop via SSH tunnel)    │
   └────────────────────────────────────────────────────────┘
```

**Files in this folder**

| Path | What it is |
|---|---|
| `app/metrics.go` | Go middleware → adds `/metrics` to WalletCore (Phase 5) |
| `nginx/walletcore.conf` | Reverse-proxy site config (Phase 4) |
| `scripts/setup-ufw.sh` | Firewall rules (Phase 2) |
| `scripts/pg_backup.sh` | `pg_dump` + gzip + rotation (Phase 7) |
| `scripts/crontab.example` | Nightly backup schedule (Phase 7) |
| `monitoring/` | Prometheus + Grafana + node-exporter compose (Phase 6) |
| `ansible/` | Reproducible host provisioning (Phase 8, optional) |

---

## Phase 0 — Prerequisites

1. **A VM.** Either:
   - **AWS Free Tier** `t3.micro`/`t2.micro` (Ubuntu 24.04), 1 vCPU / 1 GB RAM, or
   - any Ubuntu VM (DigitalOcean/Linode ~$6/mo, or local **Multipass**: `multipass launch --name wallet --memory 2G --disk 10G`).
2. **A domain for TLS.** Let's Encrypt won't issue for a bare IP. Easiest free option:
   **DuckDNS** → make `something.duckdns.org` point at your VM's public IP. (`nip.io` also works for testing.)
3. SSH access (`.pem` key for AWS, or password/key otherwise).

> 💡 **1 GB RAM is tight** for Postgres + API + Prometheus + Grafana + node-exporter.
> Add swap in Phase 1, or run Grafana on the free **Grafana Cloud** tier instead.

---

## Phase 1 — Launch + base setup

**AWS:** launch the instance; in its **Security Group** allow inbound `22`, `80`, `443` only.
(The Security Group is AWS's network firewall; `ufw` in Phase 2 is the host firewall — you want both.)

SSH in:
```bash
ssh -i your-key.pem ubuntu@<VM_PUBLIC_IP>
```

Update + add swap (protects the box from OOM on 1 GB):
```bash
sudo apt update && sudo apt -y upgrade
sudo fallocate -l 2G /swapfile && sudo chmod 600 /swapfile
sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h            # confirm swap shows up
```

Install Docker:
```bash
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER
exit    # log out/in so the docker group applies
```

> **Learning note:** `usermod -aG docker` lets you run `docker` without `sudo`. It also
> effectively grants root — fine for a personal box, worth knowing for real environments.

Copy this `walletcore-ops` folder to the VM (from your laptop):
```bash
scp -i your-key.pem -r walletcore-ops ubuntu@<VM_PUBLIC_IP>:~/
```

---

## Phase 2 — Firewall (ufw)

```bash
cd ~/walletcore-ops
sudo ./scripts/setup-ufw.sh
```
Opens only 22/80/443. **Internal ports (8080, 5432, 9090, 3000, 9100) stay closed** —
you'll reach Grafana/Prometheus through an SSH tunnel, never by opening ports. Read the
script's comments; they explain each rule.

---

## Phase 3 — Deploy WalletCore

```bash
cd ~
git clone https://github.com/paweenkit122-eng/walletcore.git
cd walletcore
docker compose up -d --build
docker compose ps                       # db + migrate(exited 0) + api(up)
curl -s localhost:8080/healthz          # -> ok
curl -s localhost:8080/readyz           # -> ok (DB reachable)
```

Smoke-test the API so there's real data to back up later:
```bash
curl -s -XPOST localhost:8080/api/v1/users   -d '{"name":"alice"}'
curl -s -XPOST localhost:8080/api/v1/topups   -d '{"account_id":1,"amount":10000}'
```
(Adjust payloads to match your handlers.)

---

## Phase 4 — Nginx reverse proxy + TLS

```bash
sudo apt -y install nginx
# edit YOUR_DOMAIN first:
nano ~/walletcore-ops/nginx/walletcore.conf
sudo cp ~/walletcore-ops/nginx/walletcore.conf /etc/nginx/sites-available/walletcore
sudo ln -s /etc/nginx/sites-available/walletcore /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

Test over plain HTTP: `curl http://YOUR_DOMAIN/healthz` → `ok`.

Add HTTPS (certbot rewrites the config to add the `:443` block + auto-renew timer):
```bash
sudo apt -y install certbot python3-certbot-nginx
sudo certbot --nginx -d YOUR_DOMAIN     # choose "redirect HTTP -> HTTPS"
curl https://YOUR_DOMAIN/healthz        # -> ok, now over TLS
```

> **Learning note:** Nginx terminates TLS and forwards plain HTTP to `127.0.0.1:8080`.
> The API never faces the internet directly; only Nginx does.

---

## Phase 5 — Add `/metrics` to the Go API

This is the only app-code change, and it's what gives you **HTTP latency** metrics.

1. Copy the middleware into the repo:
   ```bash
   cp ~/walletcore-ops/app/metrics.go ~/walletcore/internal/server/metrics.go
   ```
2. Edit `internal/server/server.go` — add the middleware + the `/metrics` route:
   ```go
   // add imports:
   "github.com/prometheus/client_golang/prometheus/promhttp"

   // inside Router(), make metricsMiddleware the FIRST middleware so it sees
   // the final status (including any 500 the Recoverer writes):
   r.Use(metricsMiddleware)
   r.Use(middleware.RequestID)
   r.Use(middleware.RealIP)
   r.Use(middleware.Logger)
   r.Use(middleware.Recoverer)
   r.Use(middleware.Timeout(15 * time.Second))

   // expose the scrape endpoint (near /healthz):
   r.Handle("/metrics", promhttp.Handler())
   ```
3. Pull the dependency, rebuild, redeploy:
   ```bash
   cd ~/walletcore
   go get github.com/prometheus/client_golang@latest
   go mod tidy
   docker compose up -d --build api
   curl -s localhost:8080/metrics | grep http_request   # see your metrics
   ```

> **Learning note:** latency is a **histogram**, not an average. Prometheus stores it in
> buckets so you can later ask for p95/p99 with `histogram_quantile(...)` (see `alerts.yml`).

---

## Phase 6 — Monitoring stack

```bash
cd ~/walletcore-ops/monitoring
docker network ls | grep walletcore     # confirm the network name
# if it's NOT walletcore_default, edit the `name:` under networks: in docker-compose.yml
docker compose up -d
docker compose ps                        # prometheus + grafana + node-exporter up
```

From your **laptop**, open a tunnel and browse the UIs (no ports exposed publicly):
```bash
ssh -i your-key.pem -L 3000:localhost:3000 -L 9090:localhost:9090 ubuntu@<VM_PUBLIC_IP>
```
- **Prometheus** → http://localhost:9090 → *Status ▸ Targets*: all 3 jobs should be `UP`.
- **Grafana** → http://localhost:3000 (admin/admin, change it). Two things are pre-wired:
  - The Prometheus **data source** (auto-provisioned).
  - A **"WalletCore — Application"** dashboard (auto-loaded, in the *WalletCore* folder):
    request rate, requests by status, error rate, and p50/p95/p99 latency — no manual build.
- For **host** metrics (CPU/RAM/disk), import the community dashboard **ID 1860**
  ("Node Exporter Full"): *Dashboards ▸ New ▸ Import ▸ 1860 ▸ select Prometheus*.

The key PromQL behind the app latency panel (worth understanding for interviews):
```promql
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))
```

---

## Phase 7 — Automated PostgreSQL backups

```bash
# one manual run to prove it works:
~/walletcore-ops/scripts/pg_backup.sh
ls -lh ~/backups                         # walletcore_YYYYMMDD_HHMMSS.sql.gz

# schedule nightly at 02:00:
crontab ~/walletcore-ops/scripts/crontab.example
crontab -l
```
The script dumps from the `db` container, gzips, keeps 7 days, and refuses to keep an empty
dump. Restore instructions are in the comments at the bottom of `pg_backup.sh`.

**Test your backup** (a backup you've never restored is a wish, not a backup):
```bash
gunzip -c ~/backups/walletcore_*.sql.gz | head -20    # sanity check it's real SQL
```

---

## Phase 8 — (Optional) Ansible: make it reproducible

Everything in Phases 1–2 and 7 can be re-done on a fresh box with one command. From your laptop:
```bash
cd walletcore-ops/ansible
# install the ufw collection once: ansible-galaxy collection install community.general
nano inventory.ini                       # set YOUR_VM_IP + key path
ansible -i inventory.ini walletcore -m ping
ansible-playbook -i inventory.ini site.yml
```
This installs packages + Docker, configures the firewall, drops the backup script, and
installs the cron job — so you could rebuild the host from scratch without clicking.

---

## Verification checklist

- [ ] `https://YOUR_DOMAIN/healthz` returns `ok` over TLS
- [ ] `sudo ufw status` shows only 22/80/443 open
- [ ] Prometheus *Targets*: `node`, `walletcore-api`, `prometheus` all UP
- [ ] Grafana Node Exporter dashboard shows live CPU/RAM/disk
- [ ] p95 latency panel renders after you hit the API a few times
- [ ] `~/backups` has a fresh `.sql.gz` and cron is installed (`crontab -l`)
- [ ] Trigger an alert on purpose (e.g. `stress-ng --cpu 2` → HighCpuUsage fires)

---

## ⚠️ Cost / teardown

AWS Free Tier = **750 hrs/month of t3.micro for 12 months**. A single always-on instance fits,
but a second one, a bigger size, or going past 12 months **bills you**. When done experimenting:
`terminate` the instance and delete its EBS volume + Elastic IP. Set a billing alert.

---

## Honest resume bullets you can write AFTER finishing this

> **Self-Hosted Linux Deployment & Monitoring** — Deployed a Go + PostgreSQL service on an
> Ubuntu VM behind Nginx with Let's Encrypt TLS and a `ufw` firewall; instrumented the app with
> Prometheus metrics and stood up Prometheus + Grafana + node-exporter for host and application
> monitoring (CPU/RAM/disk, request rate, p95 latency) with alerting; automated nightly
> `pg_dump` backups with rotation via cron, and scripted host provisioning with Ansible.

Only claim the lines you actually did. This is the project that turns "I deployed to Render"
into "I run my own production box" — exactly the Systems/DevOps signal you want.
