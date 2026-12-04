# Auggie Smith Designs — order API (plumber)
#
# Two endpoints, served behind nginx at /api/ (see deploy/):
#   POST /api/checkout      cart -> Stripe Checkout Session URL
#   POST /api/custom-order  custom-order request -> saved as JSON
#
# Configuration comes from the environment (deploy/designs-api.env):
#   STRIPE_SECRET_KEY   sk_test_... or sk_live_...  (required for /checkout)
#   SITE_URL            e.g. https://www.auggie-smith-designs.com
#   ORDERS_DIR          where custom-order requests are written
#
# Prices are always taken from data/catalog.json, never from the browser.

library(plumber)
library(jsonlite)
library(httr2)

`%||%` <- function(a, b) if (is.null(a)) b else a

# plumber evaluates this file from inside api/, so the site root is one level up.
SITE_DIR     <- Sys.getenv("SITE_DIR", normalizePath(".."))
CATALOG_FILE <- file.path(SITE_DIR, "data", "catalog.json")
stopifnot(file.exists(CATALOG_FILE))
CATALOG    <- fromJSON(CATALOG_FILE, simplifyDataFrame = TRUE)
SITE_URL   <- Sys.getenv("SITE_URL", "http://localhost:4200")
ORDERS_DIR <- Sys.getenv("ORDERS_DIR", file.path(SITE_DIR, "orders"))
MAX_QTY    <- 20L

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

  products <- CATALOG$products
  form <- list(
    mode        = "payment",
    success_url = paste0(SITE_URL, "/order-confirmed.html?session_id={CHECKOUT_SESSION_ID}"),
    cancel_url  = paste0(SITE_URL, "/cart.html"),
    `shipping_address_collection[allowed_countries][0]` = "US",
    `automatic_tax[enabled]` = "false"
  )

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
    form[[paste0(k, "[price_data][product_data][name]")]]    <- p$name
    form[[paste0(k, "[price_data][product_data][metadata][product_id]")]] <- p$id
  }

  resp <- tryCatch(
    request("https://api.stripe.com/v1/checkout/sessions") |>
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

random_id <- function() paste(sample(c(letters, 0:9), 6, TRUE), collapse = "")
