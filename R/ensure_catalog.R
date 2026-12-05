# Quarto pre-render step (see _quarto.yml).
#
# data/catalog.json is the live catalog. On the server the shop CMS edits it,
# so it is not tracked in git (a git pull would otherwise fight the CMS).
# A fresh checkout only has data/catalog.seed.json, so copy it into place
# the first time. An existing catalog.json is never touched.
live <- file.path("data", "catalog.json")
seed <- file.path("data", "catalog.seed.json")
if (!file.exists(live)) {
  if (!file.exists(seed)) stop("Neither data/catalog.json nor data/catalog.seed.json exists")
  file.copy(seed, live)
  message("Created data/catalog.json from data/catalog.seed.json")
}
