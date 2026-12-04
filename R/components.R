library(htmltools)

# Shared building blocks for Auggie Smith Designs.
# Mirrors the helpers in auggie-smith-photography/R/gallery.R so both sites
# read and feel the same.

PHOTOGRAPHY_URL <- "http://www.auggie-smith-photography.com"

# ── Catalog ────────────────────────────────────────────────────────────────────

#' Load the product catalog (data/catalog.json).
#' The same file is served to the browser for the cart and read by the
#' checkout API, so prices live in exactly one place.
load_catalog <- function(path = "data/catalog.json") {
  jsonlite::fromJSON(path, simplifyDataFrame = TRUE)
}

format_price <- function(cents) {
  sprintf("$%s", formatC(cents / 100, format = "f", digits = 2, big.mark = ","))
}

# ── Image URL helpers ──────────────────────────────────────────────────────────

#' Placeholder image until real product photos are added.
picsum_url <- function(seed, w, h) {
  sprintf("https://picsum.photos/seed/%s/%d/%d", seed, w, h)
}

# ── Layout helpers (same look as the photography site) ────────────────────────

hero_section <- function(seed, name, tagline, cta_label, cta_href,
                         secondary_label = NULL, secondary_href = NULL) {
  buttons <- list(tags$a(href = cta_href, class = "btn-photo", cta_label))
  if (!is.null(secondary_label)) {
    buttons <- c(buttons, list(
      tags$a(href = secondary_href, class = "btn-photo btn-photo-muted", secondary_label)
    ))
  }
  tags$div(
    class = "hero",
    tags$img(src = picsum_url(seed, 1920L, 1080L), class = "hero-image",
             alt = "Handmade crafts on a workbench"),
    tags$div(
      class = "hero-content",
      # Not an <h1>: Quarto would lift a bare h1 into the page title block.
      tags$p(class = "hero-name", role = "heading", `aria-level` = "1", name),
      tags$p(class = "tagline", tagline),
      do.call(tags$div, c(list(class = "hero-actions"), buttons))
    )
  )
}

section_heading <- function(heading, subtitle = NULL, id = NULL) {
  h2_args <- list(class = "section-title", heading)
  if (!is.null(id)) h2_args$id <- id
  tl <- tagList(do.call(tags$h2, h2_args), tags$hr(class = "section-divider"))
  if (!is.null(subtitle)) tl <- tagList(tl, tags$p(class = "section-subtitle", subtitle))
  tl
}

cta_block <- function(label, href, muted = FALSE) {
  btn_class <- if (muted) "btn-photo btn-photo-muted" else "btn-photo"
  tags$div(class = "cta-block", tags$a(href = href, class = btn_class, label))
}

# ── Product components ─────────────────────────────────────────────────────────

#' One product card with an add-to-cart button (handled by assets/js/cart.js).
product_card <- function(p) {
  tags$div(
    class = "product-card",
    tags$a(
      href = picsum_url(p$seed, 1600L, 1200L), class = "lightbox",
      `data-gallery` = p$category, title = p$name,
      tags$img(src = picsum_url(p$seed, 800L, 600L), alt = p$name, loading = "lazy")
    ),
    tags$div(
      class = "product-body",
      tags$div(
        class = "product-head",
        tags$h3(class = "product-name", p$name),
        tags$span(class = "product-price", format_price(p$price_cents))
      ),
      tags$p(class = "product-desc", p$description),
      tags$button(
        type = "button", class = "btn-photo btn-photo-sm add-to-cart",
        `data-product-id` = p$id, "Add to Cart"
      )
    )
  )
}

product_grid <- function(products) {
  cards <- lapply(seq_len(nrow(products)), function(i) product_card(products[i, ]))
  do.call(tags$div, c(list(class = "product-grid"), cards))
}

#' Heading + grid for one catalog category.
category_section <- function(category, products) {
  in_cat <- products[products$category == category$id, ]
  if (nrow(in_cat) == 0) return(NULL)
  tagList(
    section_heading(category$name, category$subtitle, id = category$id),
    product_grid(in_cat)
  )
}

#' Three-step "how custom orders work" strip.
steps_strip <- function(steps) {
  items <- lapply(seq_along(steps), function(i) {
    tags$div(
      class = "step",
      tags$span(class = "step-num", sprintf("%02d", i)),
      tags$h3(steps[[i]]$title),
      tags$p(steps[[i]]$text)
    )
  })
  do.call(tags$div, c(list(class = "steps"), items))
}

# ── Charity pledge ─────────────────────────────────────────────────────────────

#' One-line pledge text, built from the "charity" block in data/catalog.json.
charity_text <- function(catalog = load_catalog()) {
  ch <- catalog$charity
  sprintf("%d%% of the pre-tax price of every order goes to select charities, including %s in %s.",
          ch$percent, ch$name, ch$location)
}

#' Pledge banner used on the home page and in the cart.
charity_note <- function(catalog = load_catalog(), compact = FALSE) {
  tags$div(
    class = if (compact) "charity-note compact" else "charity-note",
    tags$i(class = "bi bi-heart", `aria-hidden` = "true"),
    tags$p(charity_text(catalog))
  )
}
