#!/usr/bin/env bash
# Generate a local self-signed TLS certificate for ims-proxy.
# For production, replace proxy/certs/ims.crt and ims.key with CA-issued certs.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERT_DIR="${ROOT_DIR}/proxy/certs"
mkdir -p "${CERT_DIR}"

openssl req -x509 -nodes -newkey rsa:2048 -days 825 \
  -keyout "${CERT_DIR}/ims.key" -out "${CERT_DIR}/ims.crt" \
  -subj "/CN=localhost" \
  -addext "subjectAltName=DNS:localhost,DNS:ims-proxy,IP:127.0.0.1" >/dev/null 2>&1

chmod 600 "${CERT_DIR}/ims.key"
echo "Generated ${CERT_DIR}/ims.crt and ${CERT_DIR}/ims.key"
