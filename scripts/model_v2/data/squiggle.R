# scripts/model_v2/data/squiggle.R
#
# Squiggle API (api.squiggle.com.au) loaders, used for benchmarks only:
# reference lines for PlusSixOne, the Aggregate, Punters and the top models.
# Nothing from Squiggle is used as a model input (decision 1, §5 of the plan).
#
# Cached to data_files/model_v2/raw/squiggle_*.parquet. Past seasons are
# fetched once; pass refresh = TRUE to re-pull (e.g. the current season).
#
# Squiggle asks API users to send a User-Agent. We send a generic one.

source(here::here("scripts", "model_v2", "utils.R"))

SQUIGGLE_UA <- "R-research-client/1.0 (httr)"

squiggle_get <- function(query) {
  url  <- paste0("https://api.squiggle.com.au/?", query)
  resp <- httr::RETRY("GET", url, httr::user_agent(SQUIGGLE_UA),
                      times = 4, pause_base = 2, quiet = TRUE)
  httr::stop_for_status(resp, task = paste("fetch", url))
  txt <- httr::content(resp, as = "text", encoding = "UTF-8")
  jsonlite::fromJSON(txt, simplifyVector = TRUE)
}

# One row per (model, game). Numeric fields come back as strings or numbers
# depending on the year, so coerce everything explicitly.
fetch_squiggle_tips <- function(year, refresh = FALSE) {
  path <- v2_raw_dir(sprintf("squiggle_tips_%d.parquet", year))
  cached(path, refresh = refresh, fetch = function() {
    Sys.sleep(1)  # be polite
    tips <- squiggle_get(sprintf("q=tips;year=%d", year))$tips
    if (length(tips) == 0) return(NULL)
    as_tibble(tips) %>%
      mutate(across(any_of(c("year", "round", "gameid", "sourceid", "hteamid",
                             "ateamid", "tipteamid", "correct", "err", "bits",
                             "margin", "confidence", "hconfidence", "hmargin")),
                    ~ suppressWarnings(as.numeric(.x))),
             across(any_of(c("date", "updated", "hteam", "ateam", "tip",
                             "source", "venue")), as.character))
  })
}

# Squiggle's game list: round names, finals flags, local time and time zone.
fetch_squiggle_games <- function(year, refresh = FALSE) {
  path <- v2_raw_dir(sprintf("squiggle_games_%d.parquet", year))
  cached(path, refresh = refresh, fetch = function() {
    Sys.sleep(1)
    games <- squiggle_get(sprintf("q=games;year=%d", year))$games
    if (length(games) == 0) return(NULL)
    as_tibble(games) %>%
      mutate(across(any_of(c("id", "year", "round", "hteamid", "ateamid",
                             "hscore", "ascore", "hgoals", "hbehinds", "agoals",
                             "abehinds", "winnerteamid", "is_final",
                             "is_grand_final", "complete")),
                    ~ suppressWarnings(as.numeric(.x))),
             across(any_of(c("date", "localtime", "tz", "unixtime", "updated",
                             "venue", "hteam", "ateam", "roundname",
                             "winner", "timestr")), as.character))
  })
}

fetch_squiggle_sources <- function(refresh = FALSE) {
  cached(v2_raw_dir("squiggle_sources.parquet"), refresh = refresh, fetch = function() {
    as_tibble(squiggle_get("q=sources")$sources) %>%
      mutate(id = as.numeric(id))
  })
}

# Squiggle bits/MAE as Squiggle reports them, one row per model per season.
squiggle_leaderboard <- function(tips) {
  tips %>%
    filter(!is.na(correct)) %>%
    group_by(year, sourceid, source) %>%
    summarise(games = n(), tips = sum(correct), bits = sum(bits),
              mae = mean(err), .groups = "drop") %>%
    group_by(year) %>%
    mutate(rank_bits = min_rank(desc(bits)), rank_mae = min_rank(mae)) %>%
    ungroup() %>%
    arrange(year, desc(bits))
}

# Load everything, from cache where possible.
load_squiggle <- function(years_tips = 2017:2026, years_games = 2000:2026,
                          refresh_years = integer(0)) {
  list(
    sources = fetch_squiggle_sources(refresh = length(refresh_years) > 0),
    tips  = map_dfr(years_tips,  ~ fetch_squiggle_tips(.x,  refresh = .x %in% refresh_years)),
    games = map_dfr(years_games, ~ fetch_squiggle_games(.x, refresh = .x %in% refresh_years))
  )
}

if (sys.nframe() == 0) {
  sq <- load_squiggle()
  message(nrow(sq$tips), " tips, ", nrow(sq$games), " games, ",
          nrow(sq$sources), " sources cached")
}
