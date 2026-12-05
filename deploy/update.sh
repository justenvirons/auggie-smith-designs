#!/usr/bin/env bash
# Pull the latest code, re-render the site, and restart the order API.
# Run on the server:  sudo /srv/auggie-smith-designs/deploy/update.sh
#
# The site folder belongs to the "shiny" user so the shop CMS (cms/app.R,
# run by Shiny Server as shiny) can save the catalog, store product photos
# and re-render the site from its Publish Site button. git and quarto run as
# shiny here too, so file ownership never drifts back to root.
set -euo pipefail

SITE_DIR=/srv/auggie-smith-designs
SITE_USER=shiny
cd "$SITE_DIR"

as_site_user() { sudo -u "$SITE_USER" -H "$@"; }

# Rebuilds change any built files git still tracks; drop those edits so the
# pull can't be blocked by them.
as_site_user git checkout -- _site 2>/dev/null || true
as_site_user git pull --ff-only
rm -rf _freeze .quarto
# R/ensure_catalog.R (pre-render) creates data/catalog.json from the seed
# file the first time. After that the CMS owns it and git leaves it alone.
as_site_user quarto render

if systemctl is-enabled --quiet designs-api 2>/dev/null; then
  systemctl restart designs-api
fi

nginx -t && systemctl reload nginx
echo "Updated $(git -c safe.directory="$SITE_DIR" rev-parse --short HEAD)"
