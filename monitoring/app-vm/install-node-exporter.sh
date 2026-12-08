#!/usr/bin/env bash
set -euo pipefail
sudo apt update
sudo apt install -y prometheus-node-exporter
sudo systemctl enable --now prometheus-node-exporter
curl -s localhost:9100/metrics | grep -m1 node_load1
