#!/usr/bin/env bash
#
# Host firewall for a single-box WalletCore deployment.
# Principle: deny everything inbound, then allow only what the public needs
# (SSH + HTTP + HTTPS). Internal ports stay closed to the world.
#
# Run once on the VM:  sudo ./setup-ufw.sh

set -euo pipefail

ufw default deny incoming
ufw default allow outgoing

ufw allow 22/tcp  comment 'SSH'
ufw allow 80/tcp  comment 'HTTP (nginx; redirects to HTTPS)'
ufw allow 443/tcp comment 'HTTPS (nginx)'

# Do NOT open these to the internet:
#   8080  API            -> reached only through nginx (127.0.0.1)
#   5432  Postgres       -> only the api container needs it
#   9090  Prometheus     -> reach via SSH tunnel
#   3000  Grafana        -> reach via SSH tunnel
#   9100  node-exporter  -> scraped in-network only
#
# To view Grafana/Prometheus from your laptop WITHOUT opening ports, tunnel:
#   ssh -L 3000:localhost:3000 -L 9090:localhost:9090 ubuntu@<VM_IP>
# then open http://localhost:3000 and http://localhost:9090 locally.

ufw --force enable
ufw status verbose
