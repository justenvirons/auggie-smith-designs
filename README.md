# Auggie Smith Designs

Companion site to [Auggie Smith Photography](https://github.com/justenvirons/auggie-smith-photography)
for advertising, ordering, and paying for handmade crafts. Built the same way as the
photography site (Quarto + R/htmltools, `darkly` theme, shared typography) and meant to
run on the same Ubuntu/nginx server.

## Pages

| Page | File | What it does |
|---|---|---|
| Home | `index.qmd` | Hero, featured pieces, how custom orders work, link to the photography site |
| Shop | `shop.qmd` | Product grid by category with Add to Cart |
| Custom Orders | `custom-orders.qmd` | Request form (idea, budget, date, reference) |
| Cart | `cart.qmd` | Cart from `localStorage`, Checkout button |
| Order Confirmed | `order-confirmed.qmd` | Stripe success / demo landing page |
| About, Contact | `about.qmd`, `contact.qmd` | Bio, contact details |

## Layout

```
_quarto.yml            site config, navbar (links to the photography site)
styles.css             base styles copied from the photography site + shop/form/cart styles
R/components.R         htmltools helpers (hero, headings, product cards)
data/catalog.seed.json starting catalog; copied to data/catalog.json (not in git) on first render
data/catalog.json      live products and prices, edited by the CMS: the single source of truth
assets/products/       product photos uploaded through the CMS (not in git)
cms/app.R              Shiny shop CMS: add/edit/remove items and categories, Publish Site
R/ensure_catalog.R     Quarto pre-render step that creates data/catalog.json from the seed
assets/js/config.js    public settings: checkout mode, API endpoints
assets/js/cart.js      cart, checkout, custom-order form
api/plumber.R          order API: /checkout, /stripe-webhook, /custom-order
api/sync_stripe_products.R  creates Stripe Products so coupons can target items
deploy/                the live server config files and steps to recreate them (deploy/README.md)
```

## Editing products: the shop CMS

Products and categories are managed in the Shiny CMS at
`https://www.auggie-smith-designs.com/cms/`, built like the photography site's CMS:

- **Add Item**: name, category, price, description, optional photo, "feature on home page".
- **Items**: table of every item with edit (including replacing or removing the photo,
  moving it to another category) and remove.
- **Categories**: add, rename, re-order (the order on the Shop page), and delete empty ones.
- **Publish Site**: re-renders the Quarto site so the changes go live. Until then the
  navbar shows "Unpublished changes".

Edits are saved straight to `data/catalog.json`, which the cart and the order API also
read, so checkout always charges the CMS price (the API reloads the file when it
changes). Item ids are set from the name when the item is created and never change,
so carts and Stripe products keep working after a rename.

Login: there is no built-in default. The CMS reads `CMS_USER` and `CMS_PASS` (or
`DESIGNS_CMS_USER` / `DESIGNS_CMS_PASS` for a login separate from the photography CMS)
from the server's `/home/shiny/.Renviron`. With nothing set, every sign-in is refused.
After 8 failed attempts in 15 minutes, sign-in is locked for the rest of that window.

`data/catalog.json` is not in git, because the CMS owns it on the server. A fresh clone
has only `data/catalog.seed.json`; the first `quarto render` copies it into place. To try
the CMS locally:

```bash
quarto render                                   # creates data/catalog.json
cd cms && CMS_USER=me CMS_PASS=secret Rscript -e 'shiny::runApp(port = 4321)'
```

Items without a photo use a placeholder from picsum.photos (their `seed`).


## Payments and orders

The site ships in **demo mode**: Checkout skips payment and the custom-order form only
shows a thank-you. To go live:

1. Create a Stripe account and copy the secret key into
   `/etc/auggie-smith-designs/designs-api.env` (see `deploy/designs-api.env.example`).
   Start with a `sk_test_` key.
2. In the Stripe dashboard add a webhook endpoint
   `https://www.auggie-smith-designs.com/api/stripe-webhook` for the
   `checkout.session.completed` event, and put its signing secret in
   `STRIPE_WEBHOOK_SECRET`.
3. Start the API (`deploy/designs-api.service`).
4. In `assets/js/config.js` set `checkoutMode: "stripe"` and
   `customOrderEndpoint: "/api/custom-order"`, then re-render.

Checkout uses Stripe Checkout (hosted page), so card details never touch this server.
The API re-prices every cart from `data/catalog.json`. Custom-order requests are saved as
JSON files in `ORDERS_DIR`. Paid orders arrive through the signed webhook and are saved
to `ORDERS_DIR/paid/<session id>.json` (customer, shipping address, cart, total). Deposits for custom work can be sent as Stripe Payment Links.

### Sales tax

Prices on the site are pre-tax. With `STRIPE_AUTOMATIC_TAX=true`, Stripe Tax adds the right
state (and local) sales tax on the payment page, based on the shipping address. Before
turning it on:

1. In the Stripe dashboard, open **Tax**, set the origin address (Oak Park, IL) and add a
   registration for Illinois, plus any other state where you register later.
2. Check the product tax codes. Every item uses `default_tax_code` (`txcd_99999999`,
   general tangible goods) unless it has its own `"tax_code"` in `data/catalog.json`.
   Gift cards are usually not taxable, so give the gift card an appropriate code from
   Stripe's tax code list.
3. Set `STRIPE_AUTOMATIC_TAX=true` in the env file and restart the API.

Stripe Tax charges a small fee per transaction; see Stripe's pricing page.

### Coupon codes

Customers enter codes on Stripe's payment page ("Add promotion code"). To make a code that
only discounts particular items:

1. Run `STRIPE_SECRET_KEY=sk_... Rscript api/sync_stripe_products.R` once. It creates a
   Stripe Product per catalog item and saves the ids into `data/catalog.json` on the server (run it as `shiny`, see the setup guide).
   Run it again after adding products.
2. In the Stripe dashboard: **Product catalog → Coupons → New**, pick percent or amount off,
   choose **Apply to specific products**, then add a customer-facing **promotion code**
   (e.g. `HOLIDAY10`) with any expiry or usage limit.

Codes that apply to the whole order work without step 1. Set `STRIPE_PROMO_CODES=false` to
hide the box.

## Local preview

```bash
quarto preview                       # site
Rscript api/run.R                    # API on 127.0.0.1:8765 (optional)
```

R packages: `htmltools`, `jsonlite`, `knitr`, `rmarkdown`; for the API also `plumber`, `httr2`.

## Deploying next to the photography site

Every push to `main` deploys automatically through `.github/workflows/deploy.yml`
(pull, render, restart the API on the server). `deploy/update.sh` is the manual fallback.

[`deploy/README.md`](deploy/README.md) lists the config files as they run on the server
today, where each one is installed, and the commands that recreate the setup.

Step-by-step server instructions are in [`server-setup-guide.qmd`](server-setup-guide.qmd):
DNS at hosting.com, nginx server block, HTTPS, Stripe keys, the API service, the CMS,
updates, and adding more domains to the same server.
