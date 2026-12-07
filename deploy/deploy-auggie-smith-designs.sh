#!/usr/bin/env bash
# Deploy auggie-smith-designs.com from GitHub main.
# Run by GitHub Actions over SSH as user "deploy" (forced command in
# ~deploy/.ssh/authorized_keys, allowed by /etc/sudoers.d/91-deploy-designs).
# Root-owned on purpose: same steps as deploy/update.sh in the repo, but this
# copy can't be changed by a git pull or by the shiny user.
#
# Installed on the server as /usr/local/sbin/deploy-auggie-smith-designs
# (root:root, mode 755). A git pull does not update that copy: after
# changing this file, install it again by hand (see deploy/README.md).
set -euo pipefail

SITE_DIR=/srv/auggie-smith-designs
SITE_USER=shiny
as_site_user() { sudo -u "$SITE_USER" -H "$@"; }

exec 9>/run/lock/deploy-auggie-smith-designs.lock
flock -w 900 9

cd "$SITE_DIR"
# Rendered files still tracked in git would block the pull; reset them.
as_site_user git ls-files -z -- _site | as_site_user xargs -0r git checkout --
as_site_user git pull --ff-only
rm -rf _freeze .quarto
as_site_user quarto render

if systemctl is-enabled --quiet designs-api 2>/dev/null; then
  systemctl restart designs-api
fi
nginx -t -q && systemctl reload nginx
echo "Deployed $(as_site_user git rev-parse --short HEAD) at $(date -Is)"
