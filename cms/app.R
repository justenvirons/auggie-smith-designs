library(shiny)
library(bslib)
library(jsonlite)
library(DT)
library(tools)

# Auggie Smith Designs — shop CMS (Shiny)
#
# Add, edit and remove shop items, manage categories, upload product photos,
# then click "Publish Site" to re-render the Quarto site. Modelled on the
# photography CMS (auggie-smith-photography/cms/app.R).
#
# Everything the shop shows lives in ../data/catalog.json, the same file the
# cart (assets/js/cart.js) and the order API (api/plumber.R) read, so prices
# stay in one place. Product photos go to ../assets/products/.

# ── Paths & config ─────────────────────────────────────────────────────────────
SITE_DIR     <- normalizePath(Sys.getenv("SITE_DIR", ".."), mustWork = FALSE)
CATALOG_FILE <- file.path(SITE_DIR, "data", "catalog.json")
SEED_FILE    <- file.path(SITE_DIR, "data", "catalog.seed.json")
IMG_DIR      <- file.path(SITE_DIR, "assets", "products")
PUBLISHED    <- file.path(SITE_DIR, "_site", "data", "catalog.json")

IMG_EXTS     <- c("jpg", "jpeg", "png", "webp")
MAX_UPLOAD_MB <- 15
options(shiny.maxRequestSize = MAX_UPLOAD_MB * 1024^2)

# Credentials come only from the environment: on the server, from
# /home/shiny/.Renviron (the shiny user's R environment file). There is no
# built-in default login. If nothing is set, every sign-in is refused.
# DESIGNS_CMS_* lets this CMS use a different login from the photography CMS;
# without them it uses the same CMS_USER / CMS_PASS as the photography CMS.
env_first <- function(...) {
  for (k in c(...)) { v <- Sys.getenv(k); if (nzchar(v)) return(v) }
  ""
}
CMS_USER <- env_first("DESIGNS_CMS_USER", "CMS_USER")
CMS_PASS <- env_first("DESIGNS_CMS_PASS", "CMS_PASS")
AUTH_CONFIGURED <- nzchar(CMS_USER) && nzchar(CMS_PASS)

# Brute-force guard, shared by every session in this R process.
MAX_FAILS   <- 8
FAIL_WINDOW <- 15 * 60   # seconds
auth_fails  <- new.env()
auth_fails$times <- numeric()

dir.create(IMG_DIR, showWarnings = FALSE, recursive = TRUE)
addResourcePath("product-images", IMG_DIR)

# ── Helpers ────────────────────────────────────────────────────────────────────
`%||%` <- function(a, b) if (!is.null(a) && length(a) > 0) a else b

blank <- function(x) is.null(x) || length(x) == 0 || is.na(x) || !nzchar(trimws(x))

slugify <- function(x) {
  s <- tolower(iconv(x, to = "ASCII//TRANSLIT", sub = ""))
  s <- gsub("[^a-z0-9]+", "-", s)
  s <- gsub("^-+|-+$", "", s)
  substr(if (nzchar(s)) s else "item", 1, 48)
}

unique_id <- function(base, taken) {
  id <- base; n <- 2L
  while (id %in% taken) { id <- paste0(base, "-", n); n <- n + 1L }
  id
}

format_price <- function(cents) {
  sprintf("$%s", formatC(cents / 100, format = "f", digits = 2, big.mark = ","))
}

empty_categories <- function() {
  data.frame(id = character(), name = character(), subtitle = character(),
             stringsAsFactors = FALSE)
}

empty_products <- function() {
  data.frame(id = character(), category = character(), name = character(),
             price_cents = integer(), description = character(),
             featured = logical(), seed = character(), image = character(),
             stringsAsFactors = FALSE)
}

# Make sure the columns the CMS edits exist. Any other fields already in the
# catalog (stripe_product_id, tax_code, ...) are kept as they are.
normalize_catalog <- function(cat) {
  cats <- cat$categories
  if (is.null(cats) || length(cats) == 0) cats <- empty_categories()
  cats <- as.data.frame(cats, stringsAsFactors = FALSE)
  for (col in c("id", "name", "subtitle"))
    if (!col %in% names(cats)) cats[[col]] <- rep(NA_character_, nrow(cats))

  prods <- cat$products
  if (is.null(prods) || length(prods) == 0) prods <- empty_products()
  prods <- as.data.frame(prods, stringsAsFactors = FALSE)
  defaults <- list(id = NA_character_, category = NA_character_, name = NA_character_,
                   price_cents = NA_integer_, description = NA_character_,
                   featured = NA, seed = NA_character_, image = NA_character_)
  for (col in names(defaults))
    if (!col %in% names(prods)) prods[[col]] <- rep(defaults[[col]], nrow(prods))
  prods$featured    <- prods$featured %in% TRUE
  prods$price_cents <- as.integer(prods$price_cents)

  cat$currency         <- cat$currency %||% "usd"
  cat$default_tax_code <- cat$default_tax_code %||% "txcd_99999999"
  cat$categories <- cats
  cat$products   <- prods
  cat
}

read_catalog <- function() {
  path <- if (file.exists(CATALOG_FILE)) CATALOG_FILE else SEED_FILE
  if (!file.exists(path))
    return(normalize_catalog(list(categories = NULL, products = NULL)))
  normalize_catalog(fromJSON(path, simplifyDataFrame = TRUE))
}

# Write to a temp file, then rename, so the site, cart and API never see a
# half-written catalog.
write_catalog <- function(cat) {
  out <- cat
  p <- out$products
  p$featured[!p$featured] <- NA             # omit "featured": false, as before
  out$products <- p
  json <- toJSON(out[c("currency", "default_tax_code", "categories", "products",
                       setdiff(names(out), c("currency", "default_tax_code",
                                             "categories", "products")))],
                 auto_unbox = TRUE, pretty = TRUE, dataframe = "rows")
  dir.create(dirname(CATALOG_FILE), showWarnings = FALSE, recursive = TRUE)
  tmp <- tempfile("catalog-", tmpdir = dirname(CATALOG_FILE), fileext = ".json")
  writeLines(json, tmp, useBytes = TRUE)
  Sys.chmod(tmp, "0644")
  file.rename(tmp, CATALOG_FILE)
}

save_image <- function(file_info, product_id) {
  ext  <- tolower(file_ext(file_info$name))
  if (ext == "jpeg") ext <- "jpg"
  name <- sprintf("%s-%s.%s", product_id, format(Sys.time(), "%Y%m%d%H%M%S"), ext)
  file.copy(file_info$datapath, file.path(IMG_DIR, name), overwrite = TRUE)
  Sys.chmod(file.path(IMG_DIR, name), "0644")
  name
}

remove_image <- function(name) {
  if (blank(name)) return(invisible())
  path <- file.path(IMG_DIR, basename(name))
  if (file.exists(path)) file.remove(path)
  invisible()
}

thumb_src <- function(image, seed, w = 240L, h = 180L) {
  ifelse(!is.na(image) & nzchar(image),
         paste0("product-images/", image),
         sprintf("https://picsum.photos/seed/%s/%d/%d", seed %||% "item", w, h))
}

has_unpublished <- function() {
  if (!file.exists(CATALOG_FILE)) return(FALSE)
  if (!file.exists(PUBLISHED)) return(TRUE)
  file.mtime(CATALOG_FILE) > file.mtime(PUBLISHED)
}

stat_card <- function(label, n) {
  card(
    class = "stat-card text-center",
    card_body(
      padding = "0.8rem",
      div(class = "stat-num", n),
      div(class = "stat-lbl text-muted", label)
    )
  )
}

alert <- function(type, icon, ...) {
  div(class = paste0("alert alert-", type, " mt-2 py-2 small"),
      tags$i(class = paste0("fa-solid fa-", icon)), " ", ...)
}

category_choices <- function(cats) setNames(cats$id, cats$name)

# ── Login page ─────────────────────────────────────────────────────────────────
login_page <- function() {
  div(
    class = "login-page",
    div(
      class = "login-card",
      div(class = "brand-badge", "AS"),
      h4("Auggie Smith Designs", class = "mt-3 mb-1"),
      p(class = "text-muted small mb-3", "Shop Management"),
      if (!AUTH_CONFIGURED)
        alert("warning", "triangle-exclamation",
              "Sign-in is not set up yet. Add CMS_USER and CMS_PASS to the ",
              "server's /home/shiny/.Renviron and restart Shiny Server."),
      textInput("login_user", NULL, placeholder = "Username", width = "100%"),
      passwordInput("login_pass", NULL, placeholder = "Password", width = "100%"),
      actionButton("login_btn", "Sign In", class = "btn-primary w-100 mt-2"),
      uiOutput("login_msg")
    ),
    # Enter submits the form
    tags$script(HTML(
      "$(document).on('keyup', '#login_user, #login_pass', function(e){
         if (e.key === 'Enter') $('#login_btn').click();
       });"
    ))
  )
}

# ── CMS page ───────────────────────────────────────────────────────────────────
cms_page <- function(cats) {
  tagList(
    div(
      class = "cms-navbar",
      div(
        class = "cms-brand",
        span(class = "brand-badge-sm", "AS"),
        span("Auggie Smith Designs — Shop CMS")
      ),
      div(
        class = "cms-nav-tabs",
        tags$button(class = "cms-tab active", `data-tab` = "dashboard",
                    tags$i(class = "fa-solid fa-gauge-high"), " Dashboard"),
        tags$button(class = "cms-tab", `data-tab` = "add",
                    tags$i(class = "fa-solid fa-plus"), " Add Item"),
        tags$button(class = "cms-tab", `data-tab` = "items",
                    tags$i(class = "fa-solid fa-store"), " Items"),
        tags$button(class = "cms-tab", `data-tab` = "categories",
                    tags$i(class = "fa-solid fa-tags"), " Categories")
      ),
      div(
        class = "cms-navbar-right",
        uiOutput("unpublished_badge", inline = TRUE),
        actionButton("publish_btn",
                     HTML('<i class="fa-solid fa-rocket"></i> Publish Site'),
                     class = "btn-sm btn-publish me-2"),
        actionButton("logout_btn",
                     HTML('<i class="fa-solid fa-arrow-right-from-bracket"></i> Log Out'),
                     class = "btn-sm btn-outline-light")
      )
    ),

    # Tab: Dashboard
    div(
      id = "tab-dashboard", class = "cms-panel active",
      div(
        class = "cms-content",
        h4("Dashboard"),
        uiOutput("dash_stats"),
        hr(class = "my-4"),
        h5("Featured on the Home Page"),
        uiOutput("dash_featured"),
        p(class = "text-muted small mt-4",
          "Changes are saved right away but appear on the website only after ",
          tags$strong("Publish Site"), ".")
      )
    ),

    # Tab: Add item
    div(
      id = "tab-add", class = "cms-panel",
      div(
        class = "cms-content",
        h4("Add Shop Item"),
        layout_columns(
          col_widths = c(5, 7),
          card(
            card_header("Item Details"),
            card_body(
              textInput("add_name", "Name", placeholder = "e.g. Photo Tile Coaster Set"),
              selectInput("add_category", "Category", choices = category_choices(cats)),
              numericInput("add_price", "Price (USD)", value = NA, min = 0.5, step = 0.01),
              textAreaInput("add_desc", "Description",
                            placeholder = "One or two sentences for the shop card", rows = 3),
              fileInput("add_image", "Photo (optional)",
                        accept = c("image/jpeg", "image/png", "image/webp"),
                        placeholder = sprintf("JPG, PNG or WebP, up to %d MB", MAX_UPLOAD_MB)),
              checkboxInput("add_featured",
                            HTML('<i class="fa-solid fa-star" style="color:#c8a96e"></i> Feature on home page'),
                            value = FALSE),
              actionButton("add_btn", HTML('<i class="fa-solid fa-plus"></i> Add Item'),
                           class = "btn-primary mt-1"),
              uiOutput("add_msg")
            )
          ),
          card(
            card_header("Photo Preview"),
            card_body(
              style = "min-height:320px; display:flex; align-items:center; justify-content:center;",
              uiOutput("add_preview_wrap")
            )
          )
        )
      )
    ),

    # Tab: Items
    div(
      id = "tab-items", class = "cms-panel",
      div(
        class = "cms-content",
        h4("Shop Items"),
        div(
          class = "d-flex align-items-center gap-3 mb-3",
          div(style = "width:220px;",
              selectInput("filter_cat", NULL,
                          choices = c("All Categories" = "all", category_choices(cats)),
                          selected = "all")),
          uiOutput("items_count")
        ),
        DTOutput("items_dt")
      )
    ),

    # Tab: Categories
    div(
      id = "tab-categories", class = "cms-panel",
      div(
        class = "cms-content",
        h4("Categories"),
        p(class = "text-muted small",
          "Categories appear on the Shop page in this order. ",
          "A category can be deleted once it has no items."),
        layout_columns(
          col_widths = c(8, 4),
          DTOutput("cats_dt"),
          card(
            card_header("Add Category"),
            card_body(
              textInput("cat_name", "Name", placeholder = "e.g. Ornaments"),
              textInput("cat_subtitle", "Subtitle (optional)",
                        placeholder = "Shown under the heading on the Shop page"),
              actionButton("cat_add_btn", HTML('<i class="fa-solid fa-plus"></i> Add Category'),
                           class = "btn-primary mt-1"),
              uiOutput("cat_msg")
            )
          )
        )
      )
    )
  )
}

# ── Main UI ────────────────────────────────────────────────────────────────────
ui <- fluidPage(
  theme = bs_theme(bootswatch = "darkly", primary = "#c8a96e"),
  title = "Auggie Smith Designs — Shop CMS",
  tags$head(
    tags$meta(name = "robots", content = "noindex, nofollow"),
    tags$link(
      rel  = "stylesheet",
      href = "https://cdnjs.cloudflare.com/ajax/libs/font-awesome/6.5.0/css/all.min.css"
    ),
    includeCSS("www/cms.css"),
    includeScript("www/cms.js")
  ),
  uiOutput("root_ui")
)

# ── Server ─────────────────────────────────────────────────────────────────────
server <- function(input, output, session) {

  logged_in <- reactiveVal(FALSE)
  catalog   <- reactiveVal(read_catalog())
  edit_id   <- reactiveVal(NULL)
  del_id    <- reactiveVal(NULL)
  cat_edit  <- reactiveVal(NULL)
  cat_del   <- reactiveVal(NULL)
  publish_tick <- reactiveVal(0)

  # Re-read the file before every change, so two open tabs don't overwrite
  # each other, then save and refresh the UI.
  update_catalog <- function(fn) {
    cat <- fn(read_catalog())
    if (is.null(cat)) return(invisible(FALSE))
    write_catalog(cat)
    catalog(read_catalog())
    invisible(TRUE)
  }

  output$root_ui <- renderUI({
    if (logged_in()) cms_page(isolate(catalog())$categories) else login_page()
  })

  # Keep category dropdowns in step when categories change.
  observe({
    req(logged_in())
    ch <- category_choices(catalog()$categories)
    updateSelectInput(session, "add_category", choices = ch,
                      selected = isolate(input$add_category))
    updateSelectInput(session, "filter_cat", choices = c("All Categories" = "all", ch),
                      selected = isolate(input$filter_cat) %||% "all")
  })

  # ── Auth ───────────────────────────────────────────────────────────────────
  observeEvent(input$login_btn, {
    now <- as.numeric(Sys.time())
    auth_fails$times <- auth_fails$times[auth_fails$times > now - FAIL_WINDOW]

    if (!AUTH_CONFIGURED) {
      output$login_msg <- renderUI(alert("danger", "circle-xmark",
                                         "Sign-in is not set up on this server."))
      return()
    }
    if (length(auth_fails$times) >= MAX_FAILS) {
      output$login_msg <- renderUI(alert("danger", "lock",
                                         "Too many failed attempts. Try again in 15 minutes."))
      return()
    }

    ok <- identical(trimws(input$login_user %||% ""), CMS_USER) &&
          identical(input$login_pass %||% "", CMS_PASS)
    if (ok) {
      catalog(read_catalog())
      logged_in(TRUE)
    } else {
      auth_fails$times <- c(auth_fails$times, now)
      Sys.sleep(1)
      output$login_msg <- renderUI(alert("danger", "circle-xmark", "Invalid credentials."))
    }
  })

  observeEvent(input$logout_btn, {
    logged_in(FALSE)
    session$reload()
  })

  # ── Navbar ─────────────────────────────────────────────────────────────────
  output$unpublished_badge <- renderUI({
    catalog(); publish_tick()
    if (has_unpublished())
      span(class = "badge bg-warning text-dark me-2", title = "Click Publish Site to update the website",
           tags$i(class = "fa-solid fa-circle-exclamation"), " Unpublished changes")
  })

  # ── Dashboard ──────────────────────────────────────────────────────────────
  output$dash_stats <- renderUI({
    cat   <- catalog()
    p     <- cat$products
    cats  <- cat$categories
    cards <- c(
      list(stat_card("Total Items", nrow(p)),
           stat_card("Featured", sum(p$featured))),
      lapply(seq_len(nrow(cats)), function(i)
        stat_card(cats$name[i], sum(p$category == cats$id[i], na.rm = TRUE)))
    )
    n <- length(cards)
    do.call(layout_columns, c(list(col_widths = rep(max(2L, 12L %/% n), n)), cards))
  })

  output$dash_featured <- renderUI({
    p <- catalog()$products
    p <- p[p$featured, , drop = FALSE]
    if (nrow(p) == 0)
      return(p(class = "text-muted", "No featured items. Tick “Feature on home page” on an item."))
    div(
      class = "recent-grid",
      lapply(seq_len(nrow(p)), function(i) {
        r <- p[i, ]
        div(
          class = "recent-card",
          tags$img(src = thumb_src(r$image, r$seed), alt = r$name, class = "recent-img"),
          div(class = "recent-meta",
              div(class = "recent-title fw-semibold small", r$name),
              span(class = "badge bg-secondary", format_price(r$price_cents)))
        )
      })
    )
  })

  # ── Add item ───────────────────────────────────────────────────────────────
  output$add_preview_wrap <- renderUI({
    if (is.null(input$add_image)) {
      div(class = "text-muted text-center",
          tags$i(class = "fa-solid fa-image fa-2x mb-2"), br(),
          "No photo selected", br(),
          span(class = "small", "A placeholder image is used until you add one."))
    } else {
      imageOutput("add_preview_img", width = "100%", height = "auto", inline = TRUE)
    }
  })

  output$add_preview_img <- renderImage({
    req(input$add_image)
    list(src = input$add_image$datapath, contentType = input$add_image$type,
         style = "max-width:100%; max-height:320px; object-fit:contain;")
  }, deleteFile = FALSE)

  validate_item <- function(name, category, price, image) {
    if (blank(name)) return("Name is required.")
    if (nchar(name) > 80) return("Name must be 80 characters or fewer.")
    if (blank(category) || !category %in% read_catalog()$categories$id)
      return("Choose a category.")
    if (is.null(price) || is.na(price) || price < 0.5)
      return("Price must be at least $0.50 (Stripe's minimum).")
    if (price > 99999) return("Price looks too high.")
    if (!is.null(image) && !tolower(file_ext(image$name)) %in% IMG_EXTS)
      return("Unsupported photo type. Use JPG, PNG or WebP.")
    NULL
  }

  observeEvent(input$add_btn, {
    req(logged_in())
    name <- trimws(input$add_name %||% "")
    err  <- validate_item(name, input$add_category, input$add_price, input$add_image)
    if (!is.null(err)) {
      output$add_msg <- renderUI(alert("warning", "triangle-exclamation", err))
      return()
    }

    update_catalog(function(cat) {
      id  <- unique_id(slugify(name), cat$products$id)
      img <- if (!is.null(input$add_image)) save_image(input$add_image, id) else NA_character_
      row <- cat$products[0, , drop = FALSE]
      row[1, ] <- NA
      row$id          <- id
      row$category    <- input$add_category
      row$name        <- name
      row$price_cents <- as.integer(round(input$add_price * 100))
      row$description <- trimws(input$add_desc %||% "")
      row$featured    <- isTRUE(input$add_featured)
      row$seed        <- paste0("craft-", id)
      row$image       <- img
      cat$products <- rbind(cat$products, row)
      cat
    })

    updateTextInput(session, "add_name", value = "")
    updateNumericInput(session, "add_price", value = NA)
    updateTextAreaInput(session, "add_desc", value = "")
    updateCheckboxInput(session, "add_featured", value = FALSE)
    session$sendCustomMessage("reset-file", "add_image")
    output$add_msg <- renderUI(alert("success", "circle-check",
                                     sprintf("“%s” added. Publish the site to show it.", name)))
  })

  # ── Items table ────────────────────────────────────────────────────────────
  filtered <- reactive({
    p  <- catalog()$products
    fc <- input$filter_cat %||% "all"
    if (fc == "all") p else p[p$category == fc, , drop = FALSE]
  })

  output$items_count <- renderUI({
    n <- nrow(filtered())
    span(class = "text-muted small", sprintf("%d item%s", n, if (n == 1L) "" else "s"))
  })

  output$items_dt <- renderDT({
    p    <- filtered()
    cats <- catalog()$categories
    if (nrow(p) == 0)
      return(datatable(data.frame(Status = "No items found."),
                       options = list(dom = "t"), rownames = FALSE))

    esc <- htmltools::htmlEscape
    cat_name <- cats$name[match(p$category, cats$id)]
    tbl <- data.frame(
      ` `       = sprintf('<img src="%s" class="dt-thumb" alt="">', esc(thumb_src(p$image, p$seed))),
      Name      = esc(p$name),
      Category  = esc(ifelse(is.na(cat_name), p$category, cat_name)),
      Price     = format_price(p$price_cents),
      Featured  = ifelse(p$featured,
                         '<span class="badge bg-warning text-dark">Yes</span>',
                         '<span class="badge bg-secondary">No</span>'),
      Actions   = sprintf(paste0(
        '<button class="btn btn-xs btn-outline-primary me-1" title="Edit" ',
        'onclick="Shiny.setInputValue(\'edit_id\',\'%1$s\',{priority:\'event\'})">',
        '<i class="fa fa-pen fa-xs"></i></button>',
        '<button class="btn btn-xs btn-outline-danger" title="Remove" ',
        'onclick="Shiny.setInputValue(\'del_id\',\'%1$s\',{priority:\'event\'})">',
        '<i class="fa fa-trash fa-xs"></i></button>'), esc(p$id)),
      check.names = FALSE, stringsAsFactors = FALSE
    )

    datatable(tbl, escape = FALSE, rownames = FALSE,
              options = list(
                pageLength = 15, dom = "frtip", autoWidth = FALSE,
                columnDefs = list(
                  list(orderable = FALSE, targets = c(0L, 5L)),
                  list(width = "72px", targets = 0L),
                  list(width = "88px", targets = 5L))))
  })
  outputOptions(output, "items_dt", suspendWhenHidden = FALSE)

  # ── Edit item ──────────────────────────────────────────────────────────────
  observeEvent(input$edit_id, {
    req(logged_in())
    p   <- catalog()$products
    row <- p[p$id == input$edit_id, , drop = FALSE]
    if (nrow(row) == 0) return()
    edit_id(row$id)
    showModal(modalDialog(
      title = "Edit Item", size = "m", easyClose = TRUE,
      div(class = "text-center mb-3",
          tags$img(src = thumb_src(row$image, row$seed), class = "edit-thumb", alt = "")),
      textInput("edit_name", "Name", value = row$name, width = "100%"),
      selectInput("edit_category", "Category",
                  choices = category_choices(catalog()$categories),
                  selected = row$category, width = "100%"),
      numericInput("edit_price", "Price (USD)", value = row$price_cents / 100,
                   min = 0.5, step = 0.01, width = "100%"),
      textAreaInput("edit_desc", "Description", value = row$description %||% "",
                    rows = 3, width = "100%"),
      fileInput("edit_image", "Replace photo (optional)", width = "100%",
                accept = c("image/jpeg", "image/png", "image/webp")),
      if (!blank(row$image))
        checkboxInput("edit_remove_image", "Remove photo (use a placeholder)", value = FALSE),
      checkboxInput("edit_featured", "Feature on home page", value = isTRUE(row$featured)),
      p(class = "text-muted small mb-0", "Item ID: ", tags$code(row$id)),
      uiOutput("edit_msg"),
      footer = tagList(
        modalButton("Cancel"),
        actionButton("save_edit", "Save Changes", class = "btn-primary")
      )
    ))
  })

  observeEvent(input$save_edit, {
    req(logged_in())
    id <- edit_id(); if (is.null(id)) return()
    name <- trimws(input$edit_name %||% "")
    err  <- validate_item(name, input$edit_category, input$edit_price, input$edit_image)
    if (!is.null(err)) {
      output$edit_msg <- renderUI(alert("warning", "triangle-exclamation", err))
      return()
    }
    update_catalog(function(cat) {
      i <- which(cat$products$id == id)
      if (length(i) != 1) return(NULL)
      old_img <- cat$products$image[i]
      if (!is.null(input$edit_image)) {
        cat$products$image[i] <- save_image(input$edit_image, id)
        remove_image(old_img)
      } else if (isTRUE(input$edit_remove_image)) {
        cat$products$image[i] <- NA_character_
        remove_image(old_img)
      }
      cat$products$name[i]        <- name
      cat$products$category[i]    <- input$edit_category
      cat$products$price_cents[i] <- as.integer(round(input$edit_price * 100))
      cat$products$description[i] <- trimws(input$edit_desc %||% "")
      cat$products$featured[i]    <- isTRUE(input$edit_featured)
      cat
    })
    edit_id(NULL)
    removeModal()
  })

  # ── Remove item ────────────────────────────────────────────────────────────
  observeEvent(input$del_id, {
    req(logged_in())
    p   <- catalog()$products
    row <- p[p$id == input$del_id, , drop = FALSE]
    if (nrow(row) == 0) return()
    del_id(row$id)
    showModal(modalDialog(
      title = "Remove Item", size = "s", easyClose = TRUE,
      p(sprintf("Remove “%s” from the shop? Its photo is deleted too. This cannot be undone.",
                row$name)),
      footer = tagList(modalButton("Cancel"),
                       actionButton("confirm_del", "Remove", class = "btn-danger"))
    ))
  })

  observeEvent(input$confirm_del, {
    req(logged_in())
    id <- del_id(); if (is.null(id)) return()
    update_catalog(function(cat) {
      i <- which(cat$products$id == id)
      if (length(i) == 0) return(NULL)
      remove_image(cat$products$image[i])
      cat$products <- cat$products[-i, , drop = FALSE]
      cat
    })
    del_id(NULL)
    removeModal()
  })

  # ── Categories ─────────────────────────────────────────────────────────────
  output$cats_dt <- renderDT({
    cats <- catalog()$categories
    p    <- catalog()$products
    if (nrow(cats) == 0)
      return(datatable(data.frame(Status = "No categories yet."),
                       options = list(dom = "t"), rownames = FALSE))
    esc <- htmltools::htmlEscape
    btn <- function(input_id, value, icon, title, cls = "btn-outline-primary")
      sprintf(paste0('<button class="btn btn-xs %s me-1" title="%s" ',
                     'onclick="Shiny.setInputValue(\'%s\',\'%s\',{priority:\'event\'})">',
                     '<i class="fa fa-%s fa-xs"></i></button>'),
              cls, title, input_id, esc(value), icon)
    tbl <- data.frame(
      Name     = esc(cats$name),
      Subtitle = esc(ifelse(is.na(cats$subtitle), "", cats$subtitle)),
      Items    = vapply(cats$id, function(id) sum(p$category == id, na.rm = TRUE), integer(1)),
      Actions  = paste0(btn("cat_up", cats$id, "arrow-up", "Move up", "btn-outline-secondary"),
                        btn("cat_down", cats$id, "arrow-down", "Move down", "btn-outline-secondary"),
                        btn("cat_edit_id", cats$id, "pen", "Edit"),
                        btn("cat_del_id", cats$id, "trash", "Delete", "btn-outline-danger")),
      check.names = FALSE, stringsAsFactors = FALSE
    )
    datatable(tbl, escape = FALSE, rownames = FALSE,
              options = list(dom = "t", ordering = FALSE, pageLength = 100,
                             columnDefs = list(list(width = "150px", targets = 3L))))
  })
  outputOptions(output, "cats_dt", suspendWhenHidden = FALSE)

  observeEvent(input$cat_add_btn, {
    req(logged_in())
    name <- trimws(input$cat_name %||% "")
    if (blank(name)) {
      output$cat_msg <- renderUI(alert("warning", "triangle-exclamation", "Name is required."))
      return()
    }
    if (tolower(name) %in% tolower(catalog()$categories$name)) {
      output$cat_msg <- renderUI(alert("warning", "triangle-exclamation",
                                       "A category with that name already exists."))
      return()
    }
    update_catalog(function(cat) {
      cats <- cat$categories
      row  <- cats[0, , drop = FALSE]
      row[1, ] <- NA
      row$id       <- unique_id(slugify(name), cats$id)
      row$name     <- name
      row$subtitle <- trimws(input$cat_subtitle %||% "")
      cat$categories <- rbind(cats, row)
      cat
    })
    updateTextInput(session, "cat_name", value = "")
    updateTextInput(session, "cat_subtitle", value = "")
    output$cat_msg <- renderUI(alert("success", "circle-check", sprintf("“%s” added.", name)))
  })

  move_category <- function(id, delta) {
    update_catalog(function(cat) {
      cats <- cat$categories
      i <- which(cats$id == id); j <- i + delta
      if (length(i) != 1 || j < 1 || j > nrow(cats)) return(NULL)
      cats[c(i, j), ] <- cats[c(j, i), ]
      cat$categories <- cats
      cat
    })
  }
  observeEvent(input$cat_up, { req(logged_in()); move_category(input$cat_up, -1L) })
  observeEvent(input$cat_down, { req(logged_in()); move_category(input$cat_down, 1L) })

  observeEvent(input$cat_edit_id, {
    req(logged_in())
    cats <- catalog()$categories
    row  <- cats[cats$id == input$cat_edit_id, , drop = FALSE]
    if (nrow(row) == 0) return()
    cat_edit(row$id)
    showModal(modalDialog(
      title = "Edit Category", size = "m", easyClose = TRUE,
      textInput("cat_edit_name", "Name", value = row$name, width = "100%"),
      textInput("cat_edit_subtitle", "Subtitle", value = row$subtitle %||% "", width = "100%"),
      p(class = "text-muted small mb-0", "Shop page anchor: ", tags$code(paste0("#", row$id))),
      uiOutput("cat_edit_msg"),
      footer = tagList(modalButton("Cancel"),
                       actionButton("cat_save", "Save Changes", class = "btn-primary"))
    ))
  })

  observeEvent(input$cat_save, {
    req(logged_in())
    id <- cat_edit(); if (is.null(id)) return()
    name <- trimws(input$cat_edit_name %||% "")
    others <- catalog()$categories
    others <- others[others$id != id, , drop = FALSE]
    if (blank(name) || tolower(name) %in% tolower(others$name)) {
      output$cat_edit_msg <- renderUI(alert("warning", "triangle-exclamation",
                                            "Enter a name that no other category uses."))
      return()
    }
    update_catalog(function(cat) {
      i <- which(cat$categories$id == id)
      if (length(i) != 1) return(NULL)
      cat$categories$name[i]     <- name
      cat$categories$subtitle[i] <- trimws(input$cat_edit_subtitle %||% "")
      cat
    })
    cat_edit(NULL)
    removeModal()
  })

  observeEvent(input$cat_del_id, {
    req(logged_in())
    cat  <- catalog()
    row  <- cat$categories[cat$categories$id == input$cat_del_id, , drop = FALSE]
    if (nrow(row) == 0) return()
    n <- sum(cat$products$category == row$id, na.rm = TRUE)
    if (n > 0) {
      showModal(modalDialog(
        title = "Category Not Empty", size = "s", easyClose = TRUE,
        p(sprintf("“%s” still has %d item%s. Move or remove them first.",
                  row$name, n, if (n == 1) "" else "s")),
        footer = modalButton("Close")))
      return()
    }
    cat_del(row$id)
    showModal(modalDialog(
      title = "Delete Category", size = "s", easyClose = TRUE,
      p(sprintf("Delete the empty category “%s”?", row$name)),
      footer = tagList(modalButton("Cancel"),
                       actionButton("cat_confirm_del", "Delete", class = "btn-danger"))
    ))
  })

  observeEvent(input$cat_confirm_del, {
    req(logged_in())
    id <- cat_del(); if (is.null(id)) return()
    update_catalog(function(cat) {
      if (any(cat$products$category == id, na.rm = TRUE)) return(NULL)
      cat$categories <- cat$categories[cat$categories$id != id, , drop = FALSE]
      cat
    })
    cat_del(NULL)
    removeModal()
  })

  # ── Publish ────────────────────────────────────────────────────────────────
  observeEvent(input$publish_btn, {
    req(logged_in())
    showModal(modalDialog(
      title = HTML('<i class="fa-solid fa-rocket"></i> Publishing Site'),
      size = "s", easyClose = FALSE, footer = NULL,
      p("Re-rendering the shop with the latest items. This may take a minute…"),
      div(class = "progress mt-2",
          div(class = "progress-bar progress-bar-striped progress-bar-animated w-100"))
    ))

    quarto <- Sys.which("quarto")
    if (quarto == "") quarto <- "/usr/local/bin/quarto"

    # Make sure the live catalog exists before rendering (first run).
    if (!file.exists(CATALOG_FILE)) write_catalog(read_catalog())

    result <- tryCatch(
      system2(quarto, args = c("render", shQuote(SITE_DIR)),
              stdout = TRUE, stderr = TRUE, wait = TRUE),
      error = function(e) structure(conditionMessage(e), status = 1L)
    )
    status <- attr(result, "status") %||% 0L
    removeModal()
    publish_tick(publish_tick() + 1)

    if (identical(as.integer(status), 0L)) {
      showModal(modalDialog(
        title = HTML('<i class="fa-solid fa-circle-check" style="color:#5cb85c"></i> Published'),
        size = "s", easyClose = TRUE,
        p("Site rebuilt successfully. Changes are now live."),
        footer = modalButton("Close")))
    } else {
      showModal(modalDialog(
        title = HTML('<i class="fa-solid fa-circle-xmark" style="color:#d9534f"></i> Render Failed'),
        size = "l", easyClose = TRUE,
        p("quarto render returned an error. Fix the problem below and publish again."),
        tags$pre(class = "small", paste(tail(result, 60), collapse = "\n")),
        footer = modalButton("Close")))
    }
  })
}

shinyApp(ui, server)
