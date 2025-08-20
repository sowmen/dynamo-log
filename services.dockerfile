# SPDX-FileCopyrightText: Copyright (c) 2025 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0

# # Stage 1: Extract DCGM exporter from NVIDIA image
FROM nvidia/dcgm-exporter:4.2.3-4.1.3-ubi9 AS dcgm-source

# Stage 2: Main application
# FROM nvcr.io/nvidia/pytorch:25.06-py3
FROM nvcr.io/nvidia/cloud-native/dcgm:4.3.1-1-ubuntu22.04

# Configure MediaTek repositories and certificates
RUN rm -rf /etc/apt/sources.list.d/* && rm -rf /etc/apt/sources.list && \
    printf "deb https://oa-mirror.mediatek.inc/ubuntu noble main restricted universe multiverse\n \
    deb https://oa-mirror.mediatek.inc/ubuntu noble-updates main restricted universe multiverse\n \
    deb https://oa-mirror.mediatek.inc/ubuntu noble-security main restricted universe multiverse\n" > /etc/apt/sources.list

COPY mtk_ca.crt /usr/local/share/ca-certificates/mtk_ca.crt
RUN update-ca-certificates --fresh

# Install required packages
RUN apt-get update && apt-get install -y \
    wget \
    supervisor \
    apt-transport-https \
    ca-certificates \
    curl \
    gnupg2 \
    tmux \
    zsh

# Install go
COPY --from=golang:latest /usr/local/go/ /usr/local/go/
ENV PATH="/usr/local/go/bin:${PATH}"

# Create directories for services
RUN mkdir -p /opt/nats /opt/etcd /opt/prometheus /opt/grafana /opt/nats-exporter /opt/dcgm \
    /var/log/supervisor /etc/supervisor/conf.d

# Install NATS Server
COPY local_installers/nats-server-v2.11.7-linux-amd64.tar.gz /tmp/nats-server.tar.gz
RUN tar -xzf /tmp/nats-server.tar.gz -C /tmp \
    && mv /tmp/nats-server-v2.11.7-linux-amd64/nats-server /opt/nats/ \
    && chmod +x /opt/nats/nats-server

# Install etcd
COPY local_installers/etcd-v3.6.4-linux-amd64.tar.gz /tmp/etcd.tar.gz
RUN tar -xzf /tmp/etcd.tar.gz -C /tmp \
    && mv /tmp/etcd-v3.6.4-linux-amd64/etcd* /opt/etcd/ \
    && chmod +x /opt/etcd/etcd*

# Install NATS Prometheus Exporter
COPY local_installers/prometheus-nats-exporter-v0.17.3-linux-x86_64.tar.gz /tmp/nats-exporter.tar.gz
RUN mkdir /tmp/nats-exporter \
    && tar -xzf /tmp/nats-exporter.tar.gz -C /tmp/nats-exporter \
    && mv /tmp/nats-exporter/prometheus-nats-exporter /opt/nats-exporter/ \
    && chmod +x /opt/nats-exporter/prometheus-nats-exporter

# Install Prometheus
COPY local_installers/prometheus-3.5.0.linux-amd64.tar.gz /tmp/prometheus.tar.gz
RUN tar -xzf /tmp/prometheus.tar.gz -C /tmp \
    && mv /tmp/prometheus-3.5.0.linux-amd64/* /opt/prometheus/ \
    && chmod +x /opt/prometheus/prometheus

# Install Grafana
COPY local_installers/grafana-enterprise-12.0.3.linux-amd64.tar.gz /tmp/grafana.tar.gz
RUN tar -xzf /tmp/grafana.tar.gz -C /tmp \
    && mv /tmp/grafana-v12.0.3/* /opt/grafana/ \
    && chmod +x /opt/grafana/bin/grafana-server

# Install DCGM
# RUN apt-get install -y --install-recommends datacenter-gpu-manager-4-cuda12
# RUN apt install --yes datacenter-gpu-manager-4-multinode-cuda12
# RUN systemctl --now enable nvidia-dcgm

# Copy DCGM Exporter from NVIDIA's official image
# RUN cd /opt/dcgm && git clone https://github.com/NVIDIA/dcgm-exporter.git \
#     && cd dcgm-exporter \
#     && make binary \
#     && make install


COPY --from=dcgm-source /usr/bin/dcgm-exporter /opt/dcgm/dcgm-exporter
RUN chmod +x /opt/dcgm/dcgm-exporter

# Create configuration files
# Prometheus config
COPY metrics/prometheus.yml /opt/prometheus/prometheus.yml

# Grafana configs
COPY metrics/grafana_dashboards /opt/grafana/conf/provisioning/dashboards/
COPY metrics/grafana-datasources.yml /opt/grafana/conf/provisioning/datasources/datasources.yml

# Create Grafana configuration
RUN cat > /opt/grafana/conf/custom.ini << 'EOF'
[server]
http_port = 3001

[security]
admin_user = dynamo
admin_password = dynamo
disable_initial_admin_creation = false
admin_password_policy = false

[users]
allow_sign_up = false

[auth]
disable_login_form = false
disable_signout_menu = false

[dashboards]
min_refresh_interval = 2s

[plugins]
enable_alpha = false
EOF

# Create supervisor configuration with service info printing
RUN cat > /etc/supervisor/conf.d/supervisord.conf << 'EOF'
[supervisord]
nodaemon=true
logfile=/var/log/supervisor/supervisord.log
pidfile=/var/run/supervisord.pid

[program:nats]
command=bash -c 'echo "🚀 Starting NATS Server on ports 4222 (client), 6222 (routing), 8222 (monitoring)" && /opt/nats/nats-server -js --trace -m 8222'
autostart=true
autorestart=true
stdout_logfile=/var/log/supervisor/nats.log
stderr_logfile=/var/log/supervisor/nats_err.log

[program:etcd]
command=bash -c 'echo "🗄️  Starting etcd Server on ports 2379 (client), 2380 (peer)" && /opt/etcd/etcd --listen-client-urls=http://0.0.0.0:2379 --advertise-client-urls=http://0.0.0.0:2379 --listen-peer-urls=http://0.0.0.0:2380 --initial-advertise-peer-urls=http://0.0.0.0:2380 --initial-cluster=default=http://0.0.0.0:2380'
autostart=true
autorestart=true
stdout_logfile=/var/log/supervisor/etcd.log
stderr_logfile=/var/log/supervisor/etcd_err.log

[program:nats-exporter]
command=bash -c 'echo "📊 Starting NATS Prometheus Exporter on port 7777" && /opt/nats-exporter/prometheus-nats-exporter -varz -connz -routez -subz -gatewayz -leafz -jsz=all http://localhost:8222'
autostart=true
autorestart=true
stdout_logfile=/var/log/supervisor/nats-exporter.log
stderr_logfile=/var/log/supervisor/nats-exporter_err.log
depends_on=nats

[program:dcgm-exporter]
command=bash -c 'echo "🎮 Starting DCGM Exporter (GPU metrics) on port 9401" && /usr/bin/dcgm-exporter'
autostart=true
autorestart=true
stdout_logfile=/var/log/supervisor/dcgm-exporter.log
stderr_logfile=/var/log/supervisor/dcgm-exporter_err.log

[program:prometheus]
command=bash -c 'echo "📈 Starting Prometheus on port 9090" && /opt/prometheus/prometheus --config.file=/opt/prometheus/prometheus.yml --storage.tsdb.path=/opt/prometheus/data --web.console.libraries=/opt/prometheus/console_libraries --web.console.templates=/opt/prometheus/consoles --web.enable-lifecycle'
autostart=true
autorestart=true
stdout_logfile=/var/log/supervisor/prometheus.log
stderr_logfile=/var/log/supervisor/prometheus_err.log
depends_on=dcgm-exporter,nats-exporter,etcd

[program:grafana]
command=bash -c 'echo "📊 Starting Grafana on port 3001 (login: dynamo/dynamo)" && /opt/grafana/bin/grafana-server --config=/opt/grafana/conf/custom.ini --homepath=/opt/grafana'
autostart=true
autorestart=true
stdout_logfile=/var/log/supervisor/grafana.log
stderr_logfile=/var/log/supervisor/grafana_err.log
depends_on=prometheus
EOF

# Create startup script that shows all services
RUN cat > /startup.sh << 'EOF'
#!/bin/bash
echo "==============================================="
echo "🐳 Consolidated Services Container Starting"
echo "==============================================="
echo "Services and their endpoints:"
echo "• NATS Server:"
echo "  - Client: localhost:4222"
echo "  - Routing: localhost:6222" 
echo "  - Monitoring: localhost:8222"
echo "• etcd Server:"
echo "  - Client: localhost:2379"
echo "  - Peer: localhost:2380"
echo "• NATS Prometheus Exporter: localhost:7777"
echo "• DCGM Exporter (GPU): localhost:9401"
echo "• Prometheus: localhost:9090"
echo "• Grafana: localhost:3001 (dynamo/dynamo)"
echo "==============================================="
echo "Starting all services with supervisor..."
echo "==============================================="
exec /usr/bin/supervisord -c /etc/supervisor/conf.d/supervisord.conf
EOF

RUN chmod +x /startup.sh


# Create health check script
RUN cat > /health-check.sh << 'EOF'
#!/bin/bash
echo "🔍 Health Check for Consolidated Services"
echo "========================================"

services=(
  "NATS:8222:/healthz"
  "etcd:2379:/health"
  "NATS-Exporter:7777:/metrics"
  "DCGM-Exporter:9401:/metrics"
  "Prometheus:9090:/-/healthy"
  "Grafana:3001:/api/health"
)

all_healthy=true

for service in "${services[@]}"; do
  IFS=':' read -r name port endpoint <<< "$service"
  echo -n "Checking $name (port $port): "
  
  if curl -s -f "http://localhost:$port$endpoint" > /dev/null 2>&1; then
    echo "✅ Healthy"
  else
    echo "❌ Unhealthy"
    all_healthy=false
  fi
done

echo "========================================"
if $all_healthy; then
  echo "🎉 All services are healthy!"
  exit 0
else
  echo "⚠️  Some services are unhealthy"
  exit 1
fi
EOF

RUN chmod +x /health-check.sh

# Create data directories
RUN mkdir -p /opt/prometheus/data /opt/grafana/data /opt/etcd/data

# Expose all ports
EXPOSE 4222 6222 8222 2379 2380 7777 9401 9090 3001

# Set environment variables
ENV NVIDIA_VISIBLE_DEVICES=all
ENV DCGM_EXPORTER_LISTEN=:9401
ENV ALLOW_NONE_AUTHENTICATION=yes

# Start with the startup script
CMD ["/startup.sh"]
