/*
 * Site configuration for Auggie Smith Designs.
 *
 * checkoutMode
 *   "demo"   – no payment is taken; checkout goes straight to the
 *              confirmation page. Safe default until Stripe is set up.
 *   "stripe" – the cart is POSTed to checkoutEndpoint, which creates a
 *              Stripe Checkout Session (api/plumber.R) and returns its URL.
 *
 * customOrderEndpoint
 *   Where the custom-order form is POSTed as JSON. Leave null to run the
 *   form in demo mode (it validates and shows a thank-you, nothing is sent).
 *
 * No secret keys belong in this file: it is public. The Stripe secret key
 * lives only in the API's environment on the server.
 */
window.SITE_CONFIG = {
  checkoutMode: "demo",
  checkoutEndpoint: "/api/checkout",
  customOrderEndpoint: null,          // e.g. "/api/custom-order"
  catalogUrl: "/data/catalog.json",
  currency: "usd"
};
