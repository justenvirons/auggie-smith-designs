# Auggie Smith Designs — order API (plumber)
#
# Endpoints, served behind nginx at /api/ (see deploy/):
#   POST /api/checkout        cart -> Stripe Checkout Session URL
#   POST /api/stripe-webhook  Stripe event -> paid order saved as JSON
#   POST /api/custom-order    custom-order request -> saved as JSON
#
# Configuration comes from the environment (deploy/designs-api.env):
#   STRIPE_SECRET_KEY      sk_test_... or sk_live_...  (required for /checkout)
#   STRIPE_WEBHOOK_SECRET  whsec_...  (required for /stripe-webhook)
#   STRIPE_AUTOMATIC_TAX   "true" to have Stripe Tax add sales tax at checkout
#                          (turn on only after Stripe Tax and your state
#                          registrations are set up in the Stripe dashboard)
#   STRIPE_PROMO_CODES     "false" to hide the coupon-code box (default on)
#   SITE_URL            e.g. https://www.auggie-smith-designs.com
#   ORDERS_DIR          where custom-order requests are written
#
# Prices are always taken from data/catalog.json, never from the browser.

library(plumber)
library(jsonlite)
library(httr2)
library(openssl)

`%||%` <- function(a, b) if (is.null(a)) b else a

# plumber evaluates this file from inside api/, so the site root is one level up.
SITE_DIR     <- Sys.getenv("SITE_DIR", normalizePath(".."))
CATALOG_FILE <- file.path(SITE_DIR, "data", "catalog.json")
stopifnot(file.exists(CATALOG_FILE))
# The shop CMS (cms/app.R) edits the catalog while the API is running, so
# re-read it whenever the file changes instead of only at startup.
catalog_cache <- new.env()
get_catalog <- function() {
  mtime <- file.mtime(CATALOG_FILE)
  if (is.null(catalog_cache$mtime) || !identical(mtime, catalog_cache$mtime)) {
    fresh <- tryCatch(fromJSON(CATALOG_FILE, simplifyDataFrame = TRUE), error = function(e) NULL)
    if (!is.null(fresh)) {
      catalog_cache$data  <- fresh
      catalog_cache$mtime <- mtime
    }
  }
  catalog_cache$data
}
stopifnot(!is.null(get_catalog()))
SITE_URL   <- Sys.getenv("SITE_URL", "http://localhost:4200")
ORDERS_DIR <- Sys.getenv("ORDERS_DIR", file.path(SITE_DIR, "orders"))
MAX_QTY    <- 20L
# Override only for local testing (e.g. stripe-mock); defaults to Stripe.
STRIPE_API <- Sys.getenv("STRIPE_API_BASE", "https://api.stripe.com")

env_flag <- function(name, default) {
  v <- tolower(Sys.getenv(name, if (default) "true" else "false"))
  v %in% c("true", "1", "yes")
}
AUTOMATIC_TAX <- env_flag("STRIPE_AUTOMATIC_TAX", FALSE)
PROMO_CODES   <- env_flag("STRIPE_PROMO_CODES", TRUE)

#* Create a Stripe Checkout Session for the cart.
#* Body: {"items": [{"id": "coaster-set", "quantity": 2}, ...]}
#* @post /checkout
#* @serializer unboxedJSON
function(req, res) {
  key <- Sys.getenv("STRIPE_SECRET_KEY")
  if (!nzchar(key)) {
    res$status <- 503
    return(list(error = "Payments are not configured yet"))
  }

  body  <- tryCatch(fromJSON(req$postBody, simplifyDataFrame = TRUE), error = function(e) NULL)
  items <- body$items
  if (is.null(items) || !is.data.frame(items) || nrow(items) == 0) {
    res$status <- 400
    return(list(error = "Cart is empty"))
  }

  CATALOG  <- get_catalog()
  products <- CATALOG$products
  form <- list(
    mode        = "payment",
    success_url = paste0(SITE_URL, "/order-confirmed.html?session_id={CHECKOUT_SESSION_ID}"),
    cancel_url  = paste0(SITE_URL, "/cart.html"),
    `shipping_address_collection[allowed_countries][0]` = "US",
    # Stripe Tax uses the shipping address to pick the state rate.
    `automatic_tax[enabled]` = if (AUTOMATIC_TAX) "true" else "false",
    # Shows "Add promotion code" on Stripe's page. Codes are made in the
    # Stripe dashboard and can be limited to specific products there.
    allow_promotion_codes = if (PROMO_CODES) "true" else "false"
  )

  summary <- character(0)
  for (i in seq_len(nrow(items))) {
    p   <- products[products$id == items$id[i], ]
    qty <- suppressWarnings(as.integer(items$quantity[i]))
    if (nrow(p) != 1 || is.na(qty) || qty < 1 || qty > MAX_QTY) {
      res$status <- 400
      return(list(error = paste("Invalid item:", items$id[i])))
    }
    k <- sprintf("line_items[%d]", i - 1)
    form[[paste0(k, "[quantity]")]]                          <- qty
    form[[paste0(k, "[price_data][currency]")]]              <- CATALOG$currency
    form[[paste0(k, "[price_data][unit_amount]")]]           <- p$price_cents
    # Prices are tax-exclusive: tax is added on top of the listed price.
    form[[paste0(k, "[price_data][tax_behavior]")]]          <- "exclusive"
    stripe_id <- p$stripe_product_id %||% NA
    if (!is.na(stripe_id) && nzchar(stripe_id)) {
      # A real Stripe Product (see api/sync_stripe_products.R): needed for
      # coupons that apply only to particular items. Tax code lives on it.
      form[[paste0(k, "[price_data][product]")]] <- stripe_id
    } else {
      form[[paste0(k, "[price_data][product_data][name]")]]     <- p$name
      tax_code <- p$tax_code %||% NA
      form[[paste0(k, "[price_data][product_data][tax_code]")]] <-
        if (is.na(tax_code)) CATALOG$default_tax_code else tax_code
      form[[paste0(k, "[price_data][product_data][metadata][product_id]")]] <- p$id
    }
    summary <- c(summary, sprintf("%s x%d", p$id, qty))
  }
  # Stripe metadata values are capped at 500 characters.
  form[["metadata[cart]"]] <- substr(paste(summary, collapse = ", "), 1, 500)

  resp <- tryCatch(
    request(paste0(STRIPE_API, "/v1/checkout/sessions")) |>
      req_auth_bearer_token(key) |>
      req_body_form(!!!form) |>
      req_error(is_error = function(r) FALSE) |>
      req_perform(),
    error = function(e) NULL
  )
  if (is.null(resp)) {
    res$status <- 502
    return(list(error = "Could not reach Stripe"))
  }

  out <- resp_body_json(resp)
  if (resp_status(resp) >= 400) {
    res$status <- 502
    return(list(error = out$error$message %||% "Stripe error"))
  }
  list(url = out$url)
}

#* Receive Stripe events. Records paid orders from checkout.session.completed.
#* Register https://<site>/api/stripe-webhook in the Stripe dashboard.
#* @post /stripe-webhook
#* @serializer unboxedJSON
function(req, res) {
  secret <- Sys.getenv("STRIPE_WEBHOOK_SECRET")
  if (!nzchar(secret)) { res$status <- 503; return(list(error = "Webhook not configured")) }

  payload <- if (!is.null(req$bodyRaw)) rawToChar(req$bodyRaw) else req$postBody
  if (!verify_stripe_signature(payload, req$HTTP_STRIPE_SIGNATURE %||% "", secret)) {
    res$status <- 400
    return(list(error = "Invalid signature"))
  }

  event <- fromJSON(payload, simplifyVector = FALSE)
  if (identical(event$type, "checkout.session.completed")) {
    s <- event$data$object
    discount <- s$total_details$amount_discount %||% 0
    order <- list(
      session_id     = s$id,
      payment_status = s$payment_status,
      amount_subtotal = s$amount_subtotal,
      amount_discount = discount,
      amount_tax     = s$total_details$amount_tax %||% 0,
      amount_total   = s$amount_total,
      currency       = s$currency,
      email          = s$customer_details$email %||% "",
      name           = s$customer_details$name %||% "",
      shipping       = s$shipping_details %||% s$collected_information$shipping_details,
      cart           = s$metadata$cart %||% "",
      created        = event$created
    )
    dir <- file.path(ORDERS_DIR, "paid")
    dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    # Named by session id, so a retried event overwrites rather than duplicates.
    write_json(order, file.path(dir, paste0(gsub("[^A-Za-z0-9_]", "", s$id), ".json")),
               auto_unbox = TRUE, pretty = TRUE, null = "null")
  }
  list(received = TRUE)
}

#* Save a custom-order request.
#* @post /custom-order
#* @serializer unboxedJSON
function(req, res) {
  b <- tryCatch(fromJSON(req$postBody), error = function(e) NULL)
  if (is.null(b)) { res$status <- 400; return(list(error = "Bad request")) }
  if (nzchar(b$website %||% "")) return(list(ok = TRUE))   # honeypot: silently drop bots

  required <- c("name", "email", "craft_type", "description")
  missing  <- required[!vapply(required, function(f) nzchar(trimws(b[[f]] %||% "")), logical(1))]
  if (length(missing) || !grepl("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", b$email, perl = TRUE)) {
    res$status <- 422
    return(list(error = "Missing or invalid fields", fields = missing))
  }

  keep <- c(required, "quantity", "budget", "needed_by", "reference_url", "use_photo")
  rec  <- lapply(setNames(keep, keep), function(f) substr(as.character(b[[f]] %||% ""), 1, 4000))
  rec$received_at <- format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")

  dir.create(ORDERS_DIR, recursive = TRUE, showWarnings = FALSE)
  file <- file.path(ORDERS_DIR, sprintf("%s-%s.json",
                    format(Sys.time(), "%Y%m%d-%H%M%S"), random_id()))
  write_json(rec, file, auto_unbox = TRUE, pretty = TRUE)
  list(ok = TRUE)
}

#' Check a Stripe-Signature header ("t=...,v1=...") against the raw body.
verify_stripe_signature <- function(payload, header, secret, tolerance = 300) {
  parts <- strsplit(strsplit(header, ",")[[1]], "=")
  ts    <- unlist(lapply(parts, function(p) if (p[1] == "t") p[2]))
  sigs  <- unlist(lapply(parts, function(p) if (p[1] == "v1") p[2]))
  if (length(ts) != 1 || length(sigs) == 0) return(FALSE)
  if (abs(as.numeric(Sys.time()) - as.numeric(ts)) > tolerance) return(FALSE)
  expected <- as.vector(as.character(sha256(charToRaw(paste0(ts, ".", payload)), key = secret)))
  expected %in% sigs
}

random_id <- function() paste(sample(c(letters, 0:9), 6, TRUE), collapse = "")
