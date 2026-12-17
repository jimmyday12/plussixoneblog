# scripts/model_v2/data/lineup_feed.R
#
# Layer B production feed (phase2-layer-b.md §12): player stats for the
# completed rounds and the named teams for the next round, turned into the
# lineup columns for the next round's games with lineup_features_safe().
#
#   mode = "live"   fetch the current season's player stats
#                   (fetch_player_stats_afl, cached as in player_stats.R) and
#                   the next round's teams (fetch_lineup_afl), mapped to our
#                   game ids through fetch_fixture_afl's match ids
#   mode = "cache"  use the cached stats and lineups only (the 2026 replay).
#                   Player rows dated on or after the cut-off are dropped, so
#                   only the next round's named teams come from the future.
#
# Nothing here may fail the weekly run: v2_lineup_feed() returns
# list(features, log), and features is only game_id (-> every game level iii,
# Layer A) whenever anything goes wrong. A game with no named team for one
# side gets the expected level for that side (lu_side_features).
#
# Round 1 (exp_roster): before a team's first game of a season, its expected
# 22 (last game's team, i.e. last season's) is checked against the AFL list
# for the new season (fetch_player_details_afl); players not on it are
# replaced by a replacement-level player. A production data fix only.
#
# Substitute / interchange: lineup positions are normalised by
# lu_normalise_positions(): anything that looks like a substitute becomes
# "SUB" (expected share e_sub), emergencies "EMERG" (dropped). 2026 lineups
# have 5 INT and no SUB; 2021-2025 have 4 INT + 1 SUB. lu_lineup_check()
# logs the counts per team so a new 2027 format shows up in the run log.

source(here::here("scripts", "model_v2", "utils.R"))
source(here::here("scripts", "model_v2", "data", "player_stats.R"))
source(here::here("scripts", "model_v2", "eval", "models", "lineups.R"))

lu_normalise_positions <- function(pos) {
  p <- toupper(trimws(as.character(pos)))
  dplyr::case_when(is.na(p) ~ NA_character_,
                   grepl("EMERG", p) ~ "EMERG",
                   grepl("SUB", p) ~ "SUB",
                   p %in% c("INT", "INTERCHANGE", "I/C", "IC") ~ "INT",
                   TRUE ~ p)
}

# Counts of named players by type, per team and game.
lu_lineup_check <- function(lu) {
  lu %>% mutate(pos = lu_normalise_positions(position)) %>%
    group_by(providerId, team) %>%
    summarise(named = sum(pos != "EMERG" | is.na(pos)), int = sum(pos == "INT", na.rm = TRUE),
              sub = sum(pos == "SUB", na.rm = TRUE), emerg = sum(pos == "EMERG", na.rm = TRUE),
              .groups = "drop") %>%
    mutate(flag = case_when(named < LU_MIN_NAMED ~ "fewer than 18 named (expected level)",
                            named > 23 ~ "more than 23 named",
                            sub > 1 ~ "more than one SUB",
                            TRUE ~ ""))
}

# Player-game table (as lu_player_games()) from stats and lineups data frames,
# with the lineup rows mapped through `idmap` (providerId -> game_id), so a
# game with no stats yet (the next round) keeps its named team.
lu_player_games_from <- function(ps, lu, matches, idmap = NULL) {
  gmap <- bind_rows(afl_match_map(ps, matches), idmap) %>%
    filter(!is.na(game_id)) %>% distinct(providerId, .keep_all = TRUE)
  st <- ps %>% transmute(providerId, team, pid = player.player.player.playerId,
                         rp = ratingPoints, tog = timeOnGroundPercentage / 100,
                         spos = player.player.position)
  ln <- lu %>% mutate(position = lu_normalise_positions(position)) %>%
    filter(is.na(position) | position != "EMERG") %>%
    transmute(providerId, team, pid = player.playerId, pos = position, named = TRUE)
  full_join(st %>% mutate(played = TRUE), ln, by = c("providerId", "team", "pid")) %>%
    inner_join(gmap, by = "providerId") %>%
    inner_join(matches %>% select(game_id, season, date, round_key), by = "game_id") %>%
    mutate(named = coalesce(named, FALSE), played = coalesce(played, FALSE),
           pos = coalesce(pos, spos),
           rp = rp / ifelse(season == 2020, 0.8, 1)) %>%
    select(game_id, season, date, round_key, team, pid, pos, named, played, rp, tog) %>%
    arrange(date, game_id, team, pid)
}

# Current lists, team -> player ids (AFL ids, as player.playerId).
fetch_lists <- function(season) {
  d <- suppressWarnings(suppressMessages(fitzRoy::fetch_player_details_afl(season)))
  if (is.null(d) || !nrow(d)) stop("no player list for ", season)
  d <- d %>% mutate(team = canonical_team(team))
  split(d$providerId, d$team)
}

# matches: every game (history + the season's fixture, results NA when
# unplayed); next_games: the rows of matches to feature; cutoff: date of the
# next round's first game.
v2_lineup_feed <- function(matches, next_games, season, cutoff, mode = c("live", "cache"),
                           lists = NULL) {
  mode <- match.arg(mode)
  log <- list(mode = mode, ok = FALSE, n_games = nrow(next_games))
  res <- tryCatch({
    if (!nrow(next_games)) stop("no games to feature")
    if (mode == "live") {
      ps_now <- fetch_player_stats_afl_season(season, refresh = TRUE)
      fx <- suppressWarnings(suppressMessages(fitzRoy::fetch_fixture_afl(season)))
      idmap <- afl_match_map(fx, matches)
      nxt <- idmap$providerId[idmap$game_id %in% next_games$game_id]
      rounds <- unique(na.omit(fx$round.roundNumber[fx$providerId %in% nxt]))
      log$afl_rounds <- rounds
      lu_next <- bind_rows(lapply(rounds, function(r) tryCatch(
        suppressWarnings(suppressMessages(fitzRoy::fetch_lineup_afl(season = season, round_number = r))),
        error = function(e) NULL)))
      if (nrow(lu_next)) lu_next <- lu_next %>% filter(providerId %in% nxt) %>%
        mutate(season = as.integer(season), team = canonical_team(teamName))
      ps <- bind_rows_loose(list(load_player_stats(2012:(season - 1)), ps_now %||% tibble()))
      lu_hist <- load_lineups(2012:(season - 1))
      lu <- bind_rows_loose(list(lu_hist, lu_next))
    } else {
      ps <- load_player_stats(2012:season)
      lu <- load_lineups(2012:season)
      idmap <- NULL
      lu_next <- lu %>% filter(providerId %in% (afl_match_map(ps, matches) %>%
                                                  filter(game_id %in% next_games$game_id) %>% pull(providerId)))
    }
    log$lineup_check <- if (NROW(lu_next)) lu_lineup_check(lu_next) else NULL
    pg <- lu_player_games_from(ps, lu, matches, idmap)
    pg <- pg %>% filter(date < cutoff | (game_id %in% next_games$game_id & named)) %>%
      mutate(played = played & date < cutoff, rp = ifelse(date < cutoff, rp, NA), tog = ifelse(date < cutoff, tog, NA))
    vp <- lu_value_params()
    # Round 1: teams without a game this season yet get the list check
    if (!is.null(lists)) {
      started <- unique(c(matches$home_team[matches$season == season & !is.na(matches$result)],
                          matches$away_team[matches$season == season & !is.na(matches$result)]))
      vp$exp_roster <- lists[setdiff(names(lists), started)]
      log$roster_teams <- names(vp$exp_roster)
      lastg <- pg %>% filter(played, team %in% names(vp$exp_roster)) %>% group_by(team) %>%
        filter(date == max(date)) %>%
        summarise(off = sum(!pid %in% vp$exp_roster[[first(team)]]), .groups = "drop")
      log$roster_replaced <- setNames(lastg$off, lastg$team)
    }
    log$named_games <- length(unique(pg$game_id[pg$named & pg$game_id %in% next_games$game_id]))
    lf <- lineup_features_safe(pg, next_games, vp)
    log$ok <- ncol(lf) > 1
    lf
  }, error = function(e) {
    log$error <<- conditionMessage(e)
    message("Layer B feed failed, falling back to Layer A: ", conditionMessage(e))
    tibble(game_id = next_games$game_id)
  })
  list(features = res, log = log)
}
