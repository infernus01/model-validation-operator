FROM mcr.microsoft.com/devcontainers/base:ubuntu-24.04

RUN apt-get update && apt-get install -y openssl curl make python3 python3-pip python3-venv && rm -rf /var/lib/apt/lists/*

# Kind (v0.31.0 - latest)
RUN curl -Lo /usr/local/bin/kind https://kind.sigs.k8s.io/dl/v0.31.0/kind-linux-amd64 && chmod +x /usr/local/bin/kind

# Kustomize (pinned to v5.5.0 for stability)
RUN curl -s "https://raw.githubusercontent.com/kubernetes-sigs/kustomize/master/hack/install_kustomize.sh" | bash -s 5.5.0 && mv kustomize /usr/local/bin/

# model_signing (Python package from sigstore/model-transparency)
RUN pip3 install --break-system-packages model-signing
