# WalletCore — Self-Hosted Linux Production Stack (Ops)

Infrastructure, monitoring, and automation for running the
[**WalletCore**](https://github.com/paweenkit122-eng/walletcore) Go + PostgreSQL
service on a real Linux VM (AWS EC2) — not a managed PaaS.

This repo is the **ops half** of WalletCore: everything needed to deploy, secure,
observe, back up, and reproduce the host. It was used to run the service on an
Ubuntu EC2 instance behind Nginx + TLS, with Prometheus/Grafana/Alertmanager
monitoring and automated PostgreSQL backups.

> The **CI/CD pipeline** (build → test → SSH-deploy to EC2) lives with the app in
> [`walletcore/.github/workflows/ci-cd.yml`](https://github.com/paweenkit122-eng/walletcore/blob/main/.github/workflows/ci-cd.yml).

---

## Architecture

```
                         Internet
                            │  (443/80 only — ufw + AWS security group)
                     ┌──────▼───────┐
                     │    Nginx     │  TLS (Let's Encrypt), reverse proxy
                     │  :80 / :443  │
                     └──────┬───────┘
                            │ 127.0.0.1:8080
   ┌────────────────────────────────────────────────────────┐
   │ Ubuntu VM (AWS EC2)            docker network            │
   │   ┌─────────┐   ┌───────────┐                            │
   │   │  api    │──▶│ postgres  │◀── pg_dump (cron, nightly) │
   │   │ :8080   │   │  :5432    │                            │
   │   └────┬────┘   └───────────┘                            │
   │        │ /metrics                                        │
   │   ┌────▼───────┐ ┌──────────────┐ ┌─────────┐ ┌────────┐ │
   │   │ Prometheus │─│ node-exporter│ │ Grafana │ │ Alert- │ │
   │   │  :9090     │ │    :9100     │ │  :3000  │ │manager │ │
   │   └────────────┘ └──────────────┘ └─────────┘ └────────┘ │
   │   (internal ports reached from laptop via SSH tunnel)    │
   └────────────────────────────────────────────────────────┘
```

Only `22/80/443` are exposed. Grafana/Prometheus/Alertmanager are bound to
`127.0.0.1` and reached over an SSH tunnel — never opened to the internet.

## What's in here

| Path | What it does |
|---|---|
| `ansible/site.yml` | **Idempotent host provisioning** — packages, Docker, ufw, backup script + cron. Rebuild the host with one command. |
| `monitoring/` | **Prometheus + Grafana + node-exporter + Alertmanager** (Docker Compose). Auto-provisioned Grafana datasource + dashboard. |
| `monitoring/prometheus/alerts.yml` | **Alert rules** — ApiDown, high p95 latency, high error rate, CPU/RAM/disk pressure. |
| `monitoring/alertmanager/alertmanager.yml` | Routes firing alerts to a notification receiver. |
| `monitoring/grafana/dashboards/walletcore.json` | App dashboard — request rate, error rate, p50/p95/p99 latency. |
| `app/metrics.go` | The Go middleware that adds a Prometheus `/metrics` endpoint to the API (HTTP latency histogram + request counters). |
| `nginx/walletcore.conf` | Reverse-proxy site config (forwards to `127.0.0.1:8080`, blocks `/metrics` publicly). |
| `scripts/pg_backup.sh` | `pg_dump` → gzip → 7-day rotation; refuses to keep an empty dump. |
| `scripts/setup-ufw.sh` | Host firewall rules (allow 22/80/443 only). |
| `scripts/crontab.example` | Nightly backup schedule. |
| `RUNBOOK.md` | **Step-by-step runbook** — every command, and *why*, from blank VM to monitored production. |

## Stack

**Ubuntu Linux · Nginx (reverse proxy) · Let's Encrypt TLS · ufw · Docker &
Docker Compose · Prometheus · Grafana · Alertmanager · node-exporter · Ansible ·
cron + pg_dump backups · AWS EC2**

## Reproduce the host

```bash
cd ansible
ansible-galaxy collection install community.general   # once (ufw module)
# set the VM IP + key in inventory.ini, then:
ansible-playbook -i inventory.ini site.yml
```

Then bring up the app and monitoring (see [`RUNBOOK.md`](RUNBOOK.md)):

```bash
# app:        docker compose up -d        (in the walletcore repo)
# monitoring: docker compose up -d        (in ./monitoring)
```

## Verified

- Provisioning playbook runs **idempotently** against the live host (`changed=0`
  on a second run).
- Monitoring scrapes the API's `/metrics`; Grafana shows live p50/p95/p99 latency
  and host CPU/RAM/disk.
- Alert rules evaluate in Prometheus and route to Alertmanager.
- Nightly backups run via cron; a **restore was tested** into a throwaway database.
- CI/CD deploys to the EC2 host on every push to `main` (~90s per run).

---

*Part of the [WalletCore](https://github.com/paweenkit122-eng/walletcore)
project — a double-entry payments backend in Go.*
