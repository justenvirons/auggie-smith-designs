# Start the order API. Run from the repository root (deploy/designs-api.service
# sets WorkingDirectory). Listens on localhost only; nginx proxies /api/ to it.
plumber::pr("api/plumber.R") |>
  plumber::pr_run(host = "127.0.0.1", port = as.integer(Sys.getenv("API_PORT", "8765")))
