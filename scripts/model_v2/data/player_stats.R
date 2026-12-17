# scripts/model_v2/data/player_stats.R
#
# Player stats and lineups via fitzRoy, cached to data_files/model_v2/raw/.
#
# Sources:
#   AFL.com.au  fetch_player_stats_afl()  2012+, includes AFL Player Rating
#               points (ratingPoints), SuperCoach-style dreamTeamPoints, etc.
#   AFL.com.au  fetch_lineup_afl()        selected teams per round. For past
#               rounds this is the final 22 (plus SUB); from 2024 it also
#               lists emergencies (position EMERG).
#   fryzigg     fetch_player_stats_fryzigg() reads http://www.fryziggafl.net,
#               plain HTTP only. Not reachable from the cloud environment
#               (its proxy only tunnels HTTPS, and the https:// endpoint has a
#               certificate for a different host). The loader is here so it
#               works where the host is reachable, but nothing depends on it.
#
# What data_files/raw-data/stats.rds already holds (checked Dec 2026): the
# AFL.com.au player stats, same 95 columns as fetch_player_stats_afl() plus
# team.name, for 2015-2023 only (81,605 rows, 1,827 games). So it's a strict
# subset of what we cache here. It's used as a fallback for those seasons if
# the AFL.com.au fetch fails.
#
# Cache layout (one file per season so a single season can be refreshed):
#   raw/player_stats_afl_<season>.parquet
#   raw/lineups_afl_<season>.parquet
#   raw/player_stats_fryzigg_<season>.parquet   (when reachable)

source(here::here("scripts", "model_v2", "utils.R"))

# Columns that are entirely NA in some seasons come back as logical; make the
# type stable across seasons so bind_rows() works on the cache.
stabilise_types <- function(df) {
  df %>%
    mutate(across(where(is.logical) & !any_of(c("player.captain",
                                                 "player.player.player.captain")),
                  as.numeric),
           across(any_of(c("player.captain", "player.player.player.captain")),
                  as.logical))
}

fetch_player_stats_afl_season <- function(season, refresh = FALSE) {
  path <- v2_raw_dir(sprintf("player_stats_afl_%d.parquet", season))
  cached(path, refresh = refresh, fetch = function() {
    df <- tryCatch(
      suppressMessages(fitzRoy::fetch_player_stats_afl(season = season)),
      error = function(e) {
        cli::cli_alert_warning("AFL.com.au stats fetch failed for {season}: {conditionMessage(e)}")
        NULL
      })
    if (is.null(df) || nrow(df) == 0) df <- player_stats_from_stats_rds(season)
    if (is.null(df)) return(NULL)
    stabilise_types(df) %>%
      mutate(season = as.integer(season),
             team = canonical_team(team.name %||% NA_character_))
  })
}

player_stats_from_stats_rds <- function(season) {
  path <- here::here("data_files", "raw-data", "stats.rds")
  if (!file.exists(path)) return(NULL)
  s <- readr::read_rds(path)
  s <- s[substr(s$utcStartTime, 1, 4) == as.character(season), ]
  if (nrow(s) == 0) return(NULL)
  cli::cli_alert_info("Using stats.rds for {season} ({nrow(s)} rows)")
  s
}

fetch_lineups_afl_season <- function(season, rounds = 0:30, refresh = FALSE) {
  path <- v2_raw_dir(sprintf("lineups_afl_%d.parquet", season))
  cached(path, refresh = refresh, fetch = function() {
    out <- map(rounds, function(r) {
      tryCatch(
        suppressWarnings(suppressMessages(
          fitzRoy::fetch_lineup_afl(season = season, round_number = r))),
        error = function(e) NULL)
    })
    out <- compact(out)
    out <- out[map_int(out, NROW) > 0]
    if (length(out) == 0) return(NULL)
    bind_rows(map(out, stabilise_types)) %>%
      mutate(season = as.integer(season),
             team = canonical_team(teamName))
  })
}

# fryzigg ships one RDS for all seasons; cache it split by season.
fetch_player_stats_fryzigg_seasons <- function(seasons, refresh = FALSE) {
  paths <- v2_raw_dir(sprintf("player_stats_fryzigg_%d.parquet", seasons))
  if (!refresh && all(file.exists(paths))) return(map_dfr(paths, read_cache))
  df <- tryCatch(
    suppressMessages(fitzRoy::fetch_player_stats_fryzigg(season = min(seasons):max(seasons))),
    error = function(e) {
      cli::cli_alert_warning("fryzigg unavailable: {conditionMessage(e)}")
      NULL
    })
  if (is.null(df) || nrow(df) == 0) return(NULL)
  df <- df %>% mutate(season = as.integer(format(as.Date(match_date), "%Y")))
  walk(seasons, function(s) {
    d <- filter(df, season == s)
    if (nrow(d) > 0) write_cache(d, v2_raw_dir(sprintf("player_stats_fryzigg_%d.parquet", s)))
  })
  df
}

# bind_rows() that tolerates a column changing type between seasons (the
# AFL API returns e.g. lastUpdated as text in some years and empty in
# others): any column whose types disagree is bound as character.
bind_rows_loose <- function(dfs) {
  if (length(dfs) == 0) return(tibble())
  types <- map(dfs, ~ map_chr(.x, ~ class(.x)[1])) %>%
    map(~ tibble(col = names(.x), type = unname(.x))) %>%
    bind_rows() %>% distinct()
  clash <- unique(types$col[duplicated(types$col)])
  dfs <- map(dfs, ~ mutate(.x, across(any_of(clash), as.character)))
  bind_rows(dfs)
}

# Load cached player stats (AFL.com.au) for a range of seasons.
load_player_stats <- function(seasons = 2012:2026) {
  paths <- v2_raw_dir(sprintf("player_stats_afl_%d.parquet", seasons))
  bind_rows_loose(map(paths[file.exists(paths)], read_cache))
}

load_lineups <- function(seasons = 2012:2026) {
  paths <- v2_raw_dir(sprintf("lineups_afl_%d.parquet", seasons))
  bind_rows_loose(map(paths[file.exists(paths)], read_cache))
}

# Map AFL.com.au match ids (providerId) to our game_id via season, Melbourne
# date and teams. Works on player stats or lineups.
afl_match_map <- function(df, matches) {
  g <- df %>%
    distinct(providerId, utcStartTime, home.team.name, away.team.name) %>%
    mutate(start = as.POSIXct(substr(utcStartTime, 1, 19), format = "%Y-%m-%dT%H:%M:%S", tz = "UTC"),
           date = as.Date(format(start, tz = "Australia/Melbourne", "%Y-%m-%d")),
           season = as.integer(format(date, "%Y")),
           home_team = canonical_team(home.team.name),
           away_team = canonical_team(away.team.name))
  key <- c("season", "date", "home_team", "away_team")
  m1 <- matches %>% select(game_id, season, date, home_team, away_team)
  # AFLM.rds has a few Grand Finals with home/away swapped: try both ways.
  m2 <- m1 %>% rename(home_team = away_team, away_team = home_team)
  g %>%
    left_join(m1, by = key) %>%
    left_join(m2 %>% rename(game_id_swapped = game_id), by = key) %>%
    transmute(providerId, game_id = coalesce(game_id, game_id_swapped))
}

# Coverage summary: games and player-rows per season for each source.
player_data_coverage <- function(seasons = 2012:2026) {
  ps <- load_player_stats(seasons)
  lu <- load_lineups(seasons)
  full_join(
    ps %>% group_by(season) %>%
      summarise(stats_games = n_distinct(providerId), stats_rows = n(),
                rating_points_na = mean(is.na(ratingPoints)), .groups = "drop"),
    lu %>% group_by(season) %>%
      summarise(lineup_games = n_distinct(providerId), lineup_rows = n(),
                emergencies = sum(position == "EMERG", na.rm = TRUE), .groups = "drop"),
    by = "season") %>%
    arrange(season)
}

if (sys.nframe() == 0) {
  args <- commandArgs(trailingOnly = TRUE)
  seasons <- if (length(args) >= 2) as.integer(args[1]):as.integer(args[2]) else 2012:2026
  for (s in seasons) {
    cli::cli_h2("Season {s}")
    fetch_player_stats_afl_season(s)
    fetch_lineups_afl_season(s)
  }
  fetch_player_stats_fryzigg_seasons(seasons)
  print(player_data_coverage(seasons), n = 50)
}
