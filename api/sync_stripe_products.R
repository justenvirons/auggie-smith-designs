# Create a Stripe Product for each catalog item that doesn't have one yet,
# and save its id back into data/catalog.json as "stripe_product_id".
#
# Why: a Stripe coupon can be limited to particular items only by Stripe
# Product id. Run this once (and again after adding products), then in the
# Stripe dashboard create a coupon -> "Apply to specific products" -> add a
# customer-facing promotion code.
#
# Usage, from the repository root:
#   STRIPE_SECRET_KEY=sk_test_... Rscript api/sync_stripe_products.R
#
# Existing ids are left alone; rename or reprice in the catalog as usual
# (prices are always sent at checkout, not stored on the Stripe Product).

library(jsonlite)
library(httr2)

key <- Sys.getenv("STRIPE_SECRET_KEY")
if (!nzchar(key)) stop("Set STRIPE_SECRET_KEY first")

path    <- "data/catalog.json"
catalog <- fromJSON(path, simplifyDataFrame = TRUE)
p       <- catalog$products
if (is.null(p$stripe_product_id)) p$stripe_product_id <- NA_character_
if (is.null(p$tax_code))          p$tax_code          <- NA_character_

for (i in seq_len(nrow(p))) {
  if (!is.na(p$stripe_product_id[i]) && nzchar(p$stripe_product_id[i])) next
  tax_code <- if (is.na(p$tax_code[i])) catalog$default_tax_code else p$tax_code[i]
  resp <- request("https://api.stripe.com/v1/products") |>
    req_auth_bearer_token(key) |>
    req_body_form(
      name                    = p$name[i],
      description             = p$description[i],
      tax_code                = tax_code,
      `metadata[product_id]`  = p$id[i]
    ) |>
    req_perform()
  p$stripe_product_id[i] <- resp_body_json(resp)$id
  message(sprintf("%-18s -> %s", p$id[i], p$stripe_product_id[i]))
}

if (all(is.na(p$tax_code))) p$tax_code <- NULL   # only keep per-item codes set by hand
catalog$products <- p
write_json(catalog, path, auto_unbox = TRUE, pretty = TRUE, na = "null")
message("Updated ", path)
