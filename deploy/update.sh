#!/usr/bin/env bash
# Pull the latest code, re-render the site, and restart the order API.
# Run on the server:  sudo /srv/auggie-smith-designs/deploy/update.sh
set -euo pipefail

SITE_DIR=/srv/auggie-smith-designs
cd "$SITE_DIR"

git pull --ff-only
rm -rf _freeze .quarto
quarto render

if systemctl is-enabled --quiet designs-api 2>/dev/null; then
  systemctl restart designs-api
fi

nginx -t && systemctl reload nginx
echo "Updated $(git rev-parse --short HEAD)"
