# scripts/model_v2/run_weekly_v2.R
#
# The v2 weekly run (Phase 3-4). Writes v1-shaped outputs to
# data_files/model_v2/processed-data/ (sims/outputs.R) from the fixed v2
# production model (tuning/v2_production.json): Layer A + B1 named lineups,
# falling back per game to the expected lineup, then Layer A.
#
#   1. Inputs (v2 schema `matches`: history with results, the season's
#      unplayed games with results NA, and the travel table):
#        live    from the live pipeline's data_files/raw-data/AFLM.rds
#                (results + the fixture in $predictions), read only, plus the
#                Squiggle game list for round numbers and kick-off times
#        replay  from the v2 caches (matches.parquet etc.) cut at a round
#   2. Layer B feed for the next round (data/lineup_feed.R). Any error gives
#      Layer A for those games; the run never fails on Layer B.
#   3. Predictions for every unplayed game with the production model
#      (shots_ratings_model: 4,000 samples a game, the harness's numbers).
#      The next round carries the lineup term; later rounds are level (iii).
#   4. Season sims (sims/season_sims.R), 10,000 by default.
#   5. Rating history and the v1-shaped files.
#   6. Shadow log: the next round's predictions from every pre-registered
#      2027 shadow config (eval/shadow_2027.R), Layer A included, appended to
#      data_files/model_v2/shadow/weekly_<season>[_replay].csv.
#   7. Run log: data_files/model_v2/logs/weekly_runs.csv.
#
# Run (repo root):
#   Rscript scripts/model_v2/run_weekly_v2.R                  # live
#   Rscript scripts/model_v2/run_weekly_v2.R replay 2026 [r]  # one round (round_number r) or every round
# Options via env: V2_SIMS (number of sims), V2_SHADOW=0 (skip the shadow log),
# V2_LINEUPS=none (skip Layer B), V2_OUT_DIR, V2_LINEUP_CARRY=0 (sims: next
# round's lineup term only, not carried into later rounds; on by default,
# list-adjustment.md §11).

source(here::here("scripts", "model_v2", "sims", "outputs.R"))
source(here::here("scripts", "model_v2", "data", "lineup_feed.R"))
source(here::here("scripts", "model_v2", "data", "matches.R"))
source(here::here("scripts", "model_v2", "data", "squiggle.R"))

V2_RESULT_COLS <- c("home_goals", "home_behinds", "home_points", "away_goals",
                    "away_behinds", "away_points", "margin", "result")
V2_LOG_DIR <- v2_data_dir("logs")

# ── v1 venue experience (2-elo_prep.R, re-implemented) ───────────────────────
# For each team-game (in Game order): games at that venue among the team's
# last 100 games, this one included.
v1_venue_exp <- function(gd) {
  long <- bind_rows(gd %>% transmute(Game, Venue, Team = Home.Team, side = "h"),
                    gd %>% transmute(Game, Venue, Team = Away.Team, side = "a")) %>%
    arrange(Team, Game)
  long$exp <- NA_real_
  for (idx in split(seq_len(nrow(long)), long$Team)) {
    v <- long$Venue[idx]
    long$exp[idx] <- vapply(seq_along(v), function(i) sum(v[max(1, i - 99):i] == v[i]), 0)
  }
  long
}

# v1's "current round": the Round of the season's last completed game. The
# 2026 Wildcard games have Round NA in AFLM.rds (a live-data quirk), which
# would make the predictions-history key NA and drop every earlier snapshot,
# so an NA round counts as one after the last numbered round.
v1_last_round <- function(res) {
  r <- last(res$Round)
  if (is.na(r)) r <- max(c(res$Round, 0), na.rm = TRUE) + 1
  r
}

# ── Inputs ───────────────────────────────────────────────────────────────────
# results: completed games in v1's schema; fixture: unplayed games (Season,
# Game, Date, Round.Number, Venue, Home.Team, Away.Team[, Round.Type]).
v2_inputs_from_v1 <- function(results, fixture, season) {
  # Between finals weeks the AFL lists the next week's games with placeholder
  # teams: keep only games between teams that have played in the last two seasons.
  known <- unique(c(results$Home.Team[results$Season >= season - 1], results$Away.Team[results$Season >= season - 1]))
  fixture <- fixture %>% filter(Home.Team %in% known, Away.Team %in% known, !Game %in% results$Game)
  fx <- fixture %>% mutate(Round.Type = if ("Round.Type" %in% names(fixture)) Round.Type else "Regular")
  gd <- bind_rows(results, fx)
  ve <- v1_venue_exp(gd)
  ve_side <- function(s) ve$exp[ve$side == s][match(gd$Game, ve$Game[ve$side == s])]
  gd <- gd %>% mutate(Home.Venue.Exp = coalesce(as.numeric(Home.Venue.Exp), ve_side("h")),
                      Away.Venue.Exp = coalesce(as.numeric(Away.Venue.Exp), ve_side("a")))
  m <- build_matches(results = gd)
  tg <- build_team_games(m)
  list(matches = m, travel = load_travel(tg, m), results_v1 = results,
       fixture_v1 = fixture %>% select(Season, Game, Date, Round.Number, Venue, Home.Team, Away.Team),
       season = season, mode = "live")
}

v2_inputs_live <- function(aflm_path = here::here("data_files", "raw-data", "AFLM.rds"),
                           refresh_squiggle = TRUE) {
  a <- readr::read_rds(aflm_path)
  res <- a$results
  fx <- (a$predictions %||% tibble()) %>% filter(!Game %in% res$Game)
  season <- if (nrow(fx)) max(fx$Season) else max(res$Season)
  if (refresh_squiggle) tryCatch(fetch_squiggle_games(season, refresh = TRUE),
                                 error = function(e) message("Squiggle games not refreshed: ", conditionMessage(e)))
  v2_inputs_from_v1(res, fx, season)
}

# Replay: the state of the world just before round `round_key` of `season`.
# During the H&A season the known fixture is the rest of the H&A season;
# once it is over, only the next finals week.
v2_inputs_replay <- function(season, round_key, matches = read_cache(v2_data_dir("matches.parquet")),
                             travel = load_travel(),
                             aflm = readr::read_rds(here::here("data_files", "raw-data", "AFLM.rds"))$results) {
  rk <- round_key
  cut <- min(matches$date[matches$round_key == rk])
  hist <- matches %>% filter(!is.na(result), date < cut)
  cur <- matches %>% filter(.data$season == !!season, !game_id %in% hist$game_id)
  up <- if (any(!cur$is_final)) cur %>% filter(!is_final) else cur %>% filter(round_key == rk)
  up <- up %>% mutate(across(any_of(V2_RESULT_COLS), ~ .x[NA]))
  fixture_v1 <- aflm %>% filter(Game %in% up$game_id) %>%
    select(Season, Game, Date, Round.Number, Venue, Home.Team, Away.Team)
  list(matches = bind_rows(hist, up), travel = travel,
       results_v1 = aflm %>% filter(Game %in% hist$game_id), fixture_v1 = fixture_v1,
       season = season, mode = "replay", cutoff = cut)
}

# ── Shadow log ───────────────────────────────────────────────────────────────
.shadow_env <- new.env()
v2_shadow_log <- function(hist, nxt, travel, feed, season, predicted_round, stamp, path) {
  tryCatch({
    if (is.null(.shadow_env$loaded)) {
      source(here::here("scripts", "model_v2", "eval", "shadow_2027.R"), local = .shadow_env)
      .shadow_env$loaded <- TRUE
    }
    S <- .shadow_env
    tl <- add_lineups(travel, feed$features)
    fx <- nxt %>% select(-any_of(V2_RESULT_COLS))
    ctx <- list(season = season, step = "weekly", mode = "round", cutoff_date = min(nxt$date), upcoming = fx)
    rows <- lapply(names(S$SHADOW_2027), function(cfg) tryCatch({
      sc <- S$SHADOW_2027[[cfg]]
      mod <- if (isTRUE(sc$b2)) {
        source(here::here("scripts", "model_v2", "eval", "models", "lineup_ml.R"), local = S)
        j <- jsonlite::read_json(get("P2_B2_JSON", envir = S), simplifyVector = TRUE)
        lfh <- load_lineup_features() %>% filter(!game_id %in% nxt$game_id)
        tb <- add_lineups(travel, bind_rows(lfh, feed$features))
        S$b2_model(sc$params(), "glmnet", j$glmnet$best, tb, j$lu_n, name = cfg, intercept = FALSE)
      } else shots_ratings_model(sc$params(), name = cfg, travel = tl, keep_samples = FALSE)
      pr <- mod$predict(hist, fx, ctx)
      tibble(game_id = pr$game_id, config = cfg, prob_home = pr$prob_home, pred_margin = pr$pred_margin,
             lineup_source = if ("lineup_source" %in% names(pr)) pr$lineup_source else "none",
             error = NA_character_)
    }, error = function(e) tibble(game_id = nxt$game_id, config = cfg, prob_home = NA_real_,
                                  pred_margin = NA_real_, lineup_source = NA_character_,
                                  error = conditionMessage(e))))
    out <- bind_rows(rows) %>% mutate(Season = season, Predicted_Round = predicted_round,
                                       Predicted_At = stamp, .before = 1)
    if (file.exists(path)) {
      ex <- read_csv(path, show_col_types = FALSE, col_types = cols(error = col_character(), .default = col_guess()))
      out <- bind_rows(ex %>% filter(!(Predicted_Round == predicted_round & game_id %in% out$game_id)) %>%
                         mutate(Predicted_At = as.character(Predicted_At)), out)
    }
    dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
    write_csv(out, path)
    out
  }, error = function(e) { message("shadow log failed: ", conditionMessage(e)); NULL })
}

# ── The run ──────────────────────────────────────────────────────────────────
.model_env <- new.env()
run_weekly_v2 <- function(inp, out_dir = Sys.getenv("V2_OUT_DIR", V2_OUT_DIR), now = Sys.time(),
                          n_sims = as.integer(Sys.getenv("V2_SIMS", "10000")),
                          lineup_mode = Sys.getenv("V2_LINEUPS", if (inp$mode == "replay") "cache" else "live"),
                          shadow = Sys.getenv("V2_SHADOW", "1") != "0", lists = NULL,
                          lineup_carry = Sys.getenv("V2_LINEUP_CARRY", "1") != "0",
                          shadow_path = NULL, log_path = file.path(V2_LOG_DIR, "weekly_runs.csv"),
                          raw_dir = out_dir) {
  t0 <- Sys.time()
  p <- v2_prod_params()
  S <- inp$season
  m <- inp$matches
  hist <- m %>% filter(!is.na(result)) %>% arrange(date, game_id)
  up <- m %>% filter(season == S, is.na(result)) %>% arrange(date, game_id)
  season_complete <- !nrow(up)
  nxt <- if (nrow(up)) up %>% filter(round_key == min(round_key)) else up
  cutoff <- if (nrow(nxt)) min(nxt$date) else as.Date(now)
  log <- list(time = format(now, "%Y-%m-%d %H:%M"), season = S, mode = inp$mode, n_upcoming = nrow(up),
              next_round = if (nrow(nxt)) nxt$round_number[1] else NA)

  # Layer B feed (never fails)
  feed <- if (lineup_mode == "none" || !nrow(nxt)) list(features = tibble(game_id = nxt$game_id), log = list(mode = "none")) else {
    if (is.null(lists) && lineup_mode == "live") {
      started <- unique(c(hist$home_team[hist$season == S], hist$away_team[hist$season == S]))
      if (length(setdiff(unique(c(nxt$home_team, nxt$away_team)), started)))
        lists <- tryCatch(fetch_lists(S), error = function(e) { message("no lists: ", conditionMessage(e)); NULL })
    }
    v2_lineup_feed(m, nxt, S, cutoff, lineup_mode, lists)
  }
  travel_lu <- tryCatch(add_lineups(inp$travel, feed$features), error = function(e) inp$travel)

  # Predictions
  pred <- NULL
  if (nrow(up)) {
    fx <- up %>% select(-any_of(V2_RESULT_COLS))
    ctx <- list(season = S, step = "weekly", mode = "round", cutoff_date = cutoff, upcoming = fx)
    pred <- tryCatch(shots_ratings_model(p, name = "v2", travel = travel_lu)$predict(hist, fx, ctx),
                     error = function(e) {
                       message("prediction with lineups failed, Layer A: ", conditionMessage(e))
                       log$pred_error <<- conditionMessage(e)
                       shots_ratings_model(modifyList(p, list(lineup = "none")), name = "v2",
                                           travel = inp$travel)$predict(hist, fx, ctx)
                     })
    if (!"lineup_source" %in% names(pred)) pred$lineup_source <- "none"
  }

  # Sims
  played <- hist %>% filter(season == S)
  sr <- NULL
  if (!season_complete) {
    eng <- v2_engine(p, travel_lu)
    eng$advance(hist)
    rem <- up %>% filter(!is_final)
    mo_next <- if (nrow(nxt) && !any(nxt$is_final)) tryCatch(eng$moments(nxt), error = function(e) NULL) else NULL
    carry <- if (lineup_carry && !is.null(mo_next))
      tryCatch(lineup_carry_terms(nxt, travel_lu, p), error = function(e) NULL) else NULL
    log$carry_teams <- NROW(carry)
    sr <- simulate_season(eng, S, played, rem, n_sims = n_sims, mo_next = mo_next, carry = carry,
                          finals_done = played %>% filter(is_final),
                          history = hist %>% filter(season >= S - 4))
  }

  # Ratings and v1-shaped tables
  rh <- v2_rating_history(hist, p, inp$travel)
  results <- v2_results_table(inp$results_v1, rh)
  elo <- v2_elo_long(results)
  preds <- if (!is.null(pred)) v2_predictions_table(inp$fixture_v1, pred) else NULL
  res_S <- results %>% filter(Season == S) %>% arrange(Game)
  current_round <- if (nrow(res_S)) v1_last_round(res_S) else 0
  res_max <- results %>% filter(Season == max(Season)) %>% arrange(Game)
  teams <- sr$teams %||% sort(unique(c(played$home_team, played$away_team)))
  o <- list(results = results, elo = elo, predictions = preds, sims = sr, season = S,
            od = v2_attack_defence(rh, results),
            current_round = current_round, sims_round = v1_last_round(res_max),
            form = v2_form(played %>% filter(!is_final), teams),
            ongoing = any(!up$is_final), season_complete = season_complete, updated = now,
            game_dat = bind_rows(inp$results_v1 %>% select(Game, Season, Round.Number, Home.Team, Away.Team),
                                 inp$fixture_v1 %>% select(Game, Season, Round.Number, Home.Team, Away.Team)))
  write_v2_outputs(o, out_dir, raw_dir)

  # Shadow log and run log
  if (shadow && nrow(nxt)) {
    sp <- shadow_path %||% v2_data_dir("shadow", sprintf("weekly_%d%s.csv", S, if (inp$mode == "replay") "_replay" else ""))
    v2_shadow_log(hist, nxt, inp$travel, feed, S, current_round, format(now, "%Y-%m-%d %H:%M"), sp)
  }
  src <- table(factor(pred$lineup_source[pred$game_id %in% nxt$game_id], c("named", "expected", "none")))
  log <- c(log, list(feed_ok = isTRUE(feed$log$ok), feed_error = feed$log$error %||% NA_character_,
                     named = src[["named"]], expected = src[["expected"]], none = src[["none"]],
                     roster_teams = length(feed$log$roster_teams %||% character(0)),
                     roster_replaced = sum(feed$log$roster_replaced %||% 0),
                     lineup_flags = sum(nzchar(feed$log$lineup_check$flag %||% character(0))),
                     sims = if (is.null(sr)) 0L else sr$n_sims, strength_sd = sr$sd %||% NA_real_,
                     seconds = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1)))
  lp <- log_path
  dir.create(dirname(lp), showWarnings = FALSE, recursive = TRUE)
  lr <- as_tibble(lapply(log, function(x) if (length(x) == 1) x else paste(x, collapse = ";")))
  if (file.exists(lp)) lr <- bind_rows(read_csv(lp, show_col_types = FALSE, col_types = cols(.default = col_character())),
                                       lr %>% mutate(across(everything(), as.character)))
  write_csv(lr, lp)
  message(sprintf("v2 weekly run: season %d, next round %s, lineup sources named %d / expected %d / none %d, %.0f s",
                  S, as.character(log$next_round), src[["named"]], src[["expected"]], src[["none"]],
                  as.numeric(difftime(Sys.time(), t0, units = "secs"))))
  invisible(list(predictions = preds, pred = pred, sims = sr, log = log, feed = feed))
}

# The switch (MODEL_VERSION=v2 in data_process.yaml): weekly_data_process.R
# fetches and cleans the data as before (its dat$results and dat$fixture, with
# v1's ELO columns for the history) and hands them here. v2 then writes v1's
# files to the live folders: processed-data/ and raw-data/.
run_weekly_v2_live <- function(results, fixture, season,
                               out_dir = here::here("data_files", "processed-data"),
                               raw_dir = here::here("data_files", "raw-data"), ...) {
  tryCatch(fetch_squiggle_games(season, refresh = TRUE),
           error = function(e) message("Squiggle games not refreshed: ", conditionMessage(e)))
  run_weekly_v2(v2_inputs_from_v1(results, fixture, season), out_dir = out_dir, raw_dir = raw_dir, ...)
}

# Replay a season round by round (Phase 4 prep): every round_key of the season.
replay_season_v2 <- function(season, rounds = NULL, ...) {
  m <- read_cache(v2_data_dir("matches.parquet")); tr <- load_travel()
  aflm <- readr::read_rds(here::here("data_files", "raw-data", "AFLM.rds"))$results
  keys <- m %>% filter(.data$season == !!season) %>% distinct(round_key, round_number) %>% arrange(round_key)
  if (!is.null(rounds)) keys <- keys %>% filter(round_number %in% rounds)
  lapply(keys$round_key, function(rk) {
    inp <- v2_inputs_replay(season, rk, m, tr, aflm)
    run_weekly_v2(inp, now = as.POSIXct(paste(inp$cutoff - 1, "20:00:00"), tz = "UTC"), ...)
  })
}

if (sys.nframe() == 0) {
  a <- commandArgs(trailingOnly = TRUE)
  if (!length(a) || a[1] == "live") {
    invisible(run_weekly_v2(v2_inputs_live()))
  } else if (a[1] == "replay") {
    invisible(replay_season_v2(as.integer(a[2]), if (length(a) > 2) as.integer(a[-(1:2)]) else NULL))
  }
}
