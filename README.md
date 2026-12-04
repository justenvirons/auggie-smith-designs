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
data/catalog.json      products and prices: the single source of truth
assets/js/config.js    public settings: checkout mode, API endpoints
assets/js/cart.js      cart, checkout, custom-order form
api/plumber.R          order API: /checkout, /stripe-webhook, /custom-order
api/sync_stripe_products.R  creates Stripe Products so coupons can target items
deploy/                nginx block, systemd unit, env example
```

## Editing products

Edit `data/catalog.json`. Prices are in cents. `seed` picks a placeholder image from
picsum.photos; replace with real photos when ready. Re-render with `quarto render`.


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
   Stripe Product per catalog item and saves the ids into `data/catalog.json` (commit that).
   Run it again after adding products.
2. In the Stripe dashboard: **Product catalog → Coupons → New**, pick percent or amount off,
   choose **Apply to specific products**, then add a customer-facing **promotion code**
   (e.g. `HOLIDAY10`) with any expiry or usage limit.

Codes that apply to the whole order work without step 1. Set `STRIPE_PROMO_CODES=false` to
hide the box.

### Charity pledge

The pledge text (10% of the pre-tax price to select charities, including Beyond Hunger in
Maywood, Illinois) comes from the `charity` block in `data/catalog.json` and appears in the
footer and on the home, shop, custom order, cart, confirmation and about pages. Each paid
order file records `charity_cents`: 10% of the subtotal after discounts and before tax.

## Local preview

```bash
quarto preview                       # site
Rscript api/run.R                    # API on 127.0.0.1:8765 (optional)
```

R packages: `htmltools`, `jsonlite`, `knitr`, `rmarkdown`; for the API also `plumber`, `httr2`.

## Deploying next to the photography site

```bash
sudo git clone https://github.com/justenvirons/auggie-smith-designs /srv/auggie-smith-designs
cd /srv/auggie-smith-designs && quarto render
sudo cp deploy/nginx-auggie-smith-designs.conf /etc/nginx/sites-available/auggie-smith-designs
sudo ln -s /etc/nginx/sites-available/auggie-smith-designs /etc/nginx/sites-enabled/
sudo certbot --nginx -d auggie-smith-designs.com -d www.auggie-smith-designs.com
sudo nginx -t && sudo systemctl reload nginx
```

Point the domain's DNS at the same server first. The API service is optional until
payments go live.
