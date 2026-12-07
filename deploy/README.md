# deploy/: the live server configuration

These files are copies of what runs on the server today
(`195.88.24.132`, Ubuntu 22.04, shared with the photography site, Posit
Connect and mail). Last checked against the server on 2026-12-06.

| File here | Installed on the server as | Owner, mode |
|---|---|---|
| `nginx-auggie-smith-designs.conf` | `/etc/nginx/sites-available/auggie-smith-designs`, linked from `sites-enabled/` | root, 644 |
| `designs-api.service` | `/etc/systemd/system/designs-api.service` | root, 644 |
| `designs-api.env.example` | `/etc/auggie-smith-designs/designs-api.env` (with real values) | root, 600 |
| `shiny-server.conf` | `/etc/shiny-server/shiny-server.conf` | root, 644 |
| `deploy-auggie-smith-designs.sh` | `/usr/local/sbin/deploy-auggie-smith-designs` | root, 755 |
| `sudoers-deploy-designs` | `/etc/sudoers.d/91-deploy-designs` | root, 440 |
| `authorized_keys.example` | `/home/deploy/.ssh/authorized_keys` (with the real public key) | deploy, 600 |
| `update.sh` | run in place: manual fallback for the deploy script | |
| `nginx-new-site-template.conf` | starting point for another domain | |

The server copies do **not** update on `git pull`. When you change one of
these files, install it again with the matching command below. When you
change the server, copy the change back here.

To compare the repository with the server:

``` bash
cd /srv/auggie-smith-designs/deploy
sudo diff nginx-auggie-smith-designs.conf /etc/nginx/sites-available/auggie-smith-designs
sudo diff designs-api.service             /etc/systemd/system/designs-api.service
sudo diff shiny-server.conf               /etc/shiny-server/shiny-server.conf
sudo diff deploy-auggie-smith-designs.sh  /usr/local/sbin/deploy-auggie-smith-designs
sudo diff sudoers-deploy-designs          /etc/sudoers.d/91-deploy-designs
```

Only comment and blank lines should differ.

## What the live setup looks like

| Piece | Value |
|---|---|
| Site folder | `/srv/auggie-smith-designs`, a git checkout of `main`, owned by `shiny:shiny` |
| Web root | `/srv/auggie-smith-designs/_site` (built by `quarto render`, not in git) |
| R | 4.2.3 at `/opt/R/4.2.3`, linked as `/usr/local/bin/R` and `/usr/local/bin/Rscript` |
| Quarto | 1.4.551 at `/opt/quarto`, linked as `/usr/local/bin/quarto` |
| Order API | `designs-api.service`, user `www-data`, `127.0.0.1:8765`, reached at `/api/` |
| API settings | `/etc/auggie-smith-designs/designs-api.env` |
| Orders | `/var/lib/auggie-smith-designs/orders`, `www-data:www-data`, mode 750 |
| Shop CMS | Shiny Server 1.5.23.1030 on `127.0.0.1:3838`, location `/designs-cms`, reached at `/cms/` |
| CMS login | `CMS_USER` / `CMS_PASS` in `/home/shiny/.Renviron` (`shiny:shiny`, 600), shared with the photography CMS |
| HTTPS | Let's Encrypt certificate `auggie-smith-designs.com` (bare domain and `www`), renewed by `certbot.timer` |
| Firewall | ufw: `Nginx Full` allowed, `3838/tcp` denied |
| Auto-deploy | GitHub Actions connects as user `deploy`, whose key can only run the deploy script |
| Checkout | demo mode (`checkoutMode: "demo"` in `assets/js/config.js`); Stripe keys in the env file are placeholders |

R and Quarto belong to Posit Connect on this server. Do not install
another R or the Quarto `.deb` over them.

## Recreate the setup from scratch

Run as a user with sudo. Each part can also be run alone to repair that
piece. DNS `A` records for `@` and `www` must already point at the
server (see `server-setup-guide.qmd`, Step 1).

### 1. R packages

``` bash
sudo /usr/local/bin/R -e "install.packages(
  c('htmltools', 'jsonlite', 'knitr', 'rmarkdown',   # site
    'plumber', 'httr2', 'openssl',                   # order API
    'shiny', 'bslib', 'DT'),                         # CMS
  repos = 'https://packagemanager.posit.co/cran/__linux__/jammy/latest')"
```

They land in `/opt/R/4.2.3/lib/R/library`, where the `shiny` and
`www-data` users can read them.

### 2. Site folder and first render

``` bash
sudo git clone https://github.com/justenvirons/auggie-smith-designs.git /srv/auggie-smith-designs
sudo chown -R shiny:shiny /srv/auggie-smith-designs
cd /srv/auggie-smith-designs
sudo -u shiny -H quarto render
ls _site                      # index.html, shop.html, cart.html, ...
```

The first render creates `data/catalog.json` from
`data/catalog.seed.json`. When restoring an existing shop, copy the
backed-up `data/catalog.json` and `assets/products/` into place first
(owned by `shiny`), then render.

### 3. Orders folder and API settings

``` bash
sudo install -d -o www-data -g www-data -m 750 /var/lib/auggie-smith-designs
sudo install -d -o www-data -g www-data -m 750 /var/lib/auggie-smith-designs/orders

sudo install -d -m 755 /etc/auggie-smith-designs
sudo install -o root -g root -m 600 deploy/designs-api.env.example \
     /etc/auggie-smith-designs/designs-api.env
sudo nano /etc/auggie-smith-designs/designs-api.env     # put in the Stripe keys
```

### 4. Order API service

``` bash
sudo cp deploy/designs-api.service /etc/systemd/system/designs-api.service
sudo systemctl daemon-reload
sudo systemctl enable --now designs-api
systemctl is-active designs-api          # active
```

### 5. Shop CMS on Shiny Server

``` bash
sudo -u shiny nano /home/shiny/.Renviron   # CMS_USER=...  and  CMS_PASS=...
sudo chown shiny:shiny /home/shiny/.Renviron && sudo chmod 600 /home/shiny/.Renviron

sudo cp /etc/shiny-server/shiny-server.conf /etc/shiny-server/shiny-server.conf.bak-$(date +%Y%m%d)
sudo cp deploy/shiny-server.conf /etc/shiny-server/shiny-server.conf
sudo systemctl restart shiny-server
sudo ufw deny 3838/tcp
```

`shiny-server.conf` holds both CMS apps, so installing it also covers
the photography CMS.

### 6. nginx and HTTPS

The nginx file names the certificate, so get the certificate first.
`certonly` leaves the nginx files alone and also creates
`/etc/letsencrypt/options-ssl-nginx.conf` and `ssl-dhparams.pem`, which
the file includes.

``` bash
sudo ufw allow 'Nginx Full'
sudo certbot certonly --nginx -d auggie-smith-designs.com -d www.auggie-smith-designs.com

sudo cp deploy/nginx-auggie-smith-designs.conf /etc/nginx/sites-available/auggie-smith-designs
sudo ln -sf /etc/nginx/sites-available/auggie-smith-designs /etc/nginx/sites-enabled/auggie-smith-designs
sudo nginx -t && sudo systemctl reload nginx
sudo certbot renew --dry-run
```

If the certificate already exists on the server, skip the `certonly`
line.

### 7. Auto-deploy from GitHub

``` bash
# Restricted user with no password
sudo adduser --disabled-password --gecos "" deploy
sudo passwd -l deploy

# The script it is allowed to run, and the sudo rule that allows it
sudo install -o root -g root -m 755 deploy/deploy-auggie-smith-designs.sh \
     /usr/local/sbin/deploy-auggie-smith-designs
sudo visudo -cf deploy/sudoers-deploy-designs
sudo install -o root -g root -m 440 deploy/sudoers-deploy-designs /etc/sudoers.d/91-deploy-designs

# A key pair for GitHub Actions
ssh-keygen -t ed25519 -N "" -C "github-actions deploy auggie-smith-designs" -f ./designs-deploy-key
sudo install -d -o deploy -g deploy -m 700 /home/deploy/.ssh
echo "restrict,command=\"sudo -n /usr/local/sbin/deploy-auggie-smith-designs\" $(cat designs-deploy-key.pub)" \
  | sudo tee -a /home/deploy/.ssh/authorized_keys >/dev/null
sudo chown deploy:deploy /home/deploy/.ssh/authorized_keys
sudo chmod 600 /home/deploy/.ssh/authorized_keys
```

Then in GitHub open **Settings → Secrets and variables → Actions**, and
save the contents of `designs-deploy-key` (the private half) as the
repository secret `DEPLOY_SSH_KEY`. Delete both key files from the
server afterward.

If the server itself is new, also update the `known_hosts` line and the
IP address in `.github/workflows/deploy.yml`
(`ssh-keyscan -t ed25519 <server ip>`).

### 8. Check

``` bash
curl -sI https://auggie-smith-designs.com | head -1            # HTTP/2 200
curl -sI http://auggie-smith-designs.com  | head -1            # 301 to https
curl -sI https://auggie-smith-designs.com/cms/ | head -1       # HTTP/2 200 (login page)
curl -s -X POST https://auggie-smith-designs.com/api/checkout \
  -H 'Content-Type: application/json' -d '{"items":[]}'        # {"error":"Cart is empty"}
systemctl is-active nginx shiny-server designs-api             # active (three times)
sudo ufw status | grep -E 'Nginx Full|3838'
```

Last, run the **Deploy to server** workflow once from the repository's
Actions tab to confirm auto-deploy works.

## What to back up

None of these are in git: `data/catalog.json`, `assets/products/`,
`/var/lib/auggie-smith-designs/orders`,
`/etc/auggie-smith-designs/designs-api.env`, `/home/shiny/.Renviron`, and
`/etc/letsencrypt` (the certificate can also simply be issued again).
