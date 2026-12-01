#!/usr/bin/env bash
#
# generate_ssl.sh
# Generates a self-signed SSL certificate and private key for the Nginx
# reverse proxy. The files are written to ./nginx/ssl/ so they can be
# mounted into the Nginx container (see docker-compose.yml).
#
set -euo pipefail

SSL_DIR="nginx/ssl"
CERT_FILE="${SSL_DIR}/cert.pem"
KEY_FILE="${SSL_DIR}/key.pem"

# Create the destination directory (idempotent).
mkdir -p "${SSL_DIR}"

echo "Generating self-signed certificate in ${SSL_DIR}/ ..."

openssl req -x509 -nodes -days 365 \
    -newkey rsa:2048 \
    -keyout "${KEY_FILE}" \
    -out "${CERT_FILE}" \
    -subj "/C=US/ST=State/L=City/O=University/OU=Networking/CN=localhost"

# Restrict permissions: the private key must not be world-readable.
chmod 600 "${KEY_FILE}"
chmod 644 "${CERT_FILE}"

echo "Done."
echo "  Certificate: ${CERT_FILE}"
echo "  Private key: ${KEY_FILE}"
echo
echo "Note: this is a self-signed certificate. Browsers will show a warning;"
echo "use 'curl -k' or accept the exception when testing."
