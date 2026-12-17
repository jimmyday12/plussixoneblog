# scripts/model_v2/sims/outputs.R
#
# Phase 3 output contract: v2 writes the same files and columns as v1
# (scripts/weekly_data_process/weekly_data_process.R, read only) into
# data_files/model_v2/processed-data/. Additive extras only:
#   predictions: Home.Score.Pred, Away.Score.Pred, Margin.SD, Lineup.Source
#   sims:        Perc is the real simulated percentage (not 100 / back-filled)
#
# ELO columns: v2 has no Elo. The "ELO" is the combined team rating in points
# of margin against an average team at a neutral venue,
#   (attack + defence) x (1 + 5 x league conversion)   [shots -> points]
# put on the familiar scale as 1500 + that. ELO_pre is the rating before a
# game (after the season carry for a season's first game), ELO the rating
# after it. v2's ratings start in 1990 (start_season); rows before 1990
# keep v1's values from the input, so the history files keep every game.
#
# Files (same names as v1; raw-data files go to the same folder):
#   AFLM_results.csv, AFLM_predictions.csv, AFLM_predictions_history_<yr>.csv,
#   AFLM_elo.csv, AFLM_sims_combined.csv, AFLM_sims_history.csv,
#   AFLM_home_away_ongoing.csv, predictions.csv (Monash, raw-data style),
#   predictions_new.csv, current_elo.csv, AFLM.rds, AFLM_sims.rds,
#   AFLM_sims_summary.csv, AFLM_sims_positions.csv

source(here::here("scripts", "model_v2", "sims", "season_sims.R"))

V2_OUT_DIR <- v2_data_dir("processed-data")
ELO_BASE <- 1500

rating_points <- function(st, t) (st$att[t] + st$def[t]) * (1 + 5 * st$conv)

# ── Rating history (per game) ────────────────────────────────────────────────
# Pre- and post-game ratings for every game in `history` (matches rows with
# results), plus the pre-game Layer A probability and mean margin (analytic,
# from the pre-game state, as v1's results file has v1's pre-game numbers).
# Cached in `cache_env` so a longer history only processes the new games.
.rating_cache <- new.env()
v2_rating_history <- function(history, params, travel, cache_env = .rating_cache) {
  p <- modifyList(modifyList(SR_PARAMS, params), list(lineup = "none"))
  h <- history %>% filter(season >= p$start_season, !is.na(result)) %>% arrange(date, game_id)
  ids <- h$game_id
  nc <- length(cache_env$ids %||% integer(0))
  if (!is.null(cache_env$state) && nc <= length(ids) && identical(cache_env$ids, ids[seq_len(nc)])) {
    new <- h[-seq_len(nc), ]
  } else {
    cache_env$state <- sr_new_state(0); cache_env$teams <- character(0)
    cache_env$rows <- NULL; new <- h
  }
  if (nrow(new)) {
    ti <- function(x) {
      nw <- setdiff(unique(x), cache_env$teams)
      if (length(nw)) cache_env$teams <- c(cache_env$teams, nw)
      match(x, cache_env$teams)
    }
    f <- sr_features(new, travel, ti)
    st <- sr_grow(cache_env$state, length(cache_env$teams))
    teams <- cache_env$teams
    out <- matrix(NA_real_, f$n, 10)
    for (i in seq_len(f$n)) {
      hi <- f$h[i]; ai <- f$a[i]
      pre <- sr_init_teams(sr_regress(st, p, f$season[i]), p, c(hi, ai), teams)
      mo <- sr_predict_moments(st, f, i, p, teams)
      st <- sr_process(st, f, i, p, teams)
      k <- 1 + 5 * st$conv
      out[i, ] <- c(rating_points(pre, hi), rating_points(pre, ai),
                    rating_points(st, hi), rating_points(st, ai), mo$prob_normal, mo$mean_margin,
                    st$att[hi] * k, st$def[hi] * k, st$att[ai] * k, st$def[ai] * k)
    }
    cache_env$state <- st
    cache_env$rows <- bind_rows(cache_env$rows, tibble(
      game_id = f$game_id, home_pre = out[, 1], away_pre = out[, 2],
      home_post = out[, 3], away_post = out[, 4], prob = out[, 5], margin = out[, 6],
      home_att = out[, 7], home_def = out[, 8], away_att = out[, 9], away_def = out[, 10]))
  }
  cache_env$ids <- ids
  cache_env$rows %>% filter(game_id %in% ids)
}

# ── v1-schema tables ─────────────────────────────────────────────────────────
# results_v1: completed games in v1's schema (AFLM.rds $results); rh: rating history.
v2_results_table <- function(results_v1, rh) {
  r <- results_v1 %>% left_join(rh, by = c("Game" = "game_id"))
  has <- !is.na(r$home_pre)
  r %>% mutate(
    Home.ELO_pre = ifelse(has, ELO_BASE + home_pre, Home.ELO_pre),
    Away.ELO_pre = ifelse(has, ELO_BASE + away_pre, Away.ELO_pre),
    Home.ELO = ifelse(has, ELO_BASE + home_post, Home.ELO),
    Away.ELO = ifelse(has, ELO_BASE + away_post, Away.ELO),
    Probability = ifelse(has, prob, Probability),
    Prediction = ifelse(has, margin, Prediction)) %>%
    select(all_of(names(results_v1)))
}

# The v1 elo_to_long() (new_elo_model.R), re-implemented.
v2_elo_long <- function(results) {
  bind_rows(
    results %>% select(Date, Game, Round, Round.Number, Team = Home.Team, ELO = Home.ELO,
                       ELO_pre = Home.ELO_pre) %>% mutate(Status = "Home"),
    results %>% select(Date, Game, Round, Round.Number, Team = Away.Team, ELO = Away.ELO,
                       ELO_pre = Away.ELO_pre) %>% mutate(Status = "Away")) %>%
    mutate(ELO = as.numeric(ELO), ELO_pre = as.numeric(ELO_pre)) %>%
    group_by(Team) %>% arrange(Game)
}

# Attack and defence (points a game against an average team; higher is better
# for both) after each team's latest game. Attack + Defence = ELO - 1500.
v2_attack_defence <- function(rh, results) {
  g <- rh %>% inner_join(results %>% select(Game, Home.Team, Away.Team), by = c("game_id" = "Game"))
  bind_rows(g %>% transmute(Game = game_id, Team = Home.Team, Attack = home_att, Defence = home_def),
            g %>% transmute(Game = game_id, Team = Away.Team, Attack = away_att, Defence = away_def)) %>%
    group_by(Team) %>% slice_max(Game, n = 1, with_ties = FALSE) %>% ungroup() %>%
    select(Team, Attack, Defence)
}

v2_current_elo <- function(elo, updated, od = NULL) {
  elo %>% group_by(Team) %>% filter(Game == max(Game)) %>% filter(Game > 16000) %>%
    arrange(desc(ELO)) %>%
    mutate(ELO_change = ELO - ELO_pre, Season = format(Date, "%Y")) %>%
    select(Team, Date, Game, Season, Round, ELO, ELO_pre, ELO_change) %>%
    mutate(Updated = updated) %>%
    { if (is.null(od)) . else left_join(., od, by = "Team") }
}

# fixture_v1: Season, Game, Date, Round.Number, Venue, Home.Team, Away.Team.
# pred: the production model's predictions (harness columns) keyed by game_id.
v2_predictions_table <- function(fixture_v1, pred) {
  sd_m <- vapply(pred$score_samples, function(s) stats::sd(s[, 1] - s[, 2]), 0)
  pr <- tibble(Game = pred$game_id, Probability = round(pred$prob_home, 3),
               Prediction = round(pred$pred_margin, 1),
               Home.Score.Pred = round(pred$pred_home_score, 1),
               Away.Score.Pred = round(pred$pred_away_score, 1),
               Margin.SD = round(sd_m, 1),
               Lineup.Source = pred$lineup_source %||% rep("none", nrow(pred)))
  fixture_v1 %>% inner_join(pr, by = "Game") %>%
    mutate(Day = format(Date, "%a, %d"), Time = format(Date, "%H:%M"),
           Result = case_when(Probability > 0.5 ~ paste(Home.Team, "by", round(abs(Prediction), 0)),
                              Probability < 0.5 ~ paste(Away.Team, "by", round(abs(Prediction), 0)),
                              TRUE ~ "Draw")) %>%
    select(Season, Game, Date, Day, Time, Round.Number, Venue, Home.Team, Away.Team,
           Prediction, Probability, Result, Home.Score.Pred, Away.Score.Pred, Margin.SD, Lineup.Source) %>%
    arrange(Date, Game)
}

# Predictions history: the v1 logic (weekly_data_process.R "Save predictions history").
v2_update_pred_history <- function(path, preds, results, game_dat, current_round, predicted_at) {
  cur <- results %>% filter(Season == max(preds$Season)) %>%
    anti_join(preds, by = c("Season", "Round.Number", "Home.Team", "Away.Team")) %>%
    mutate(Predicted_Round = current_round, Predicted_At = predicted_at, Time = NA_character_) %>%
    select(any_of(names(preds)), Predicted_Round, Predicted_At, Time)
  new <- preds %>% mutate(Predicted_Round = current_round, Predicted_At = predicted_at,
                          Time = as.character(Time)) %>% bind_rows(cur)
  if (!file.exists(path)) { write_csv(new, path); return(invisible(new)) }
  ex <- read_csv(path, show_col_types = FALSE, guess_max = 1e5,
                 col_types = cols(Day = col_character(), Time = col_character(),
                                  Predicted_At = col_character(), Result = col_character(),
                                  Lineup.Source = col_character(), .default = col_guess()))
  if (!nrow(ex)) { write_csv(new, path); return(invisible(new)) }
  for (nm in setdiff(c("Lineup.Source"), names(ex))) ex[[nm]] <- NA_character_
  ex <- ex %>% mutate(Time = as.character(Time), Predicted_At = as.character(Predicted_At),
                      Lineup.Source = as.character(Lineup.Source)) %>%
    filter(Predicted_Round != unique(new$Predicted_Round)) %>% select(-Game) %>%
    left_join(game_dat %>% select(Game, Season, Round.Number, Home.Team, Away.Team),
              by = c("Season", "Round.Number", "Home.Team", "Away.Team"))
  comb <- bind_rows(ex, new)
  latest <- comb %>% group_by(Game) %>% slice_max(Predicted_Round, n = 1, with_ties = FALSE) %>%
    ungroup() %>% select(Game, Date_latest = Date, Day_latest = Day)
  comb <- comb %>% left_join(latest, by = "Game") %>%
    mutate(Date = Date_latest, Day = Day_latest) %>% select(-Date_latest, -Day_latest)
  write_csv(comb, path)
  invisible(comb)
}

# ── Sims tables ──────────────────────────────────────────────────────────────
# v1 sim_data_all: one row per sim and team.
v2_sim_data_all <- function(sr) {
  sr$sims %>% transmute(Sim, Team, Wins, Margin, Games, Perc, Rank,
                        Top.10 = Rank <= 10, Top.4 = Rank < 5, Top.2 = Rank < 3, Top.1 = Rank == 1) %>%
    arrange(Sim, Rank)
}

v2_sim_summary <- function(sr, season, round) {
  sr$summary %>% transmute(Team, Season = season, Round = round, Margin, Wins, Perc,
                           Top.10, Top.4, Top.2, Top.1)
}

# v1 count_sims(): ladder-position frequencies (%), with the text labels.
v2_sim_count <- function(sim_all, summary, n_sims, season, round) {
  sc <- sim_all %>% ungroup() %>% select(Team, Rank) %>% table() %>% as.data.frame() %>%
    group_by(Team) %>% mutate(Freq = Freq / n_sims * 100)
  sc$Freq[sc$Freq == 0] <- NA
  sc$Team <- factor(sc$Team, levels = summary %>% arrange(Wins) %>% pull(Team))
  sc %>% group_by(Team) %>%
    mutate(order = dense_rank(desc(Freq)),
           txt = case_when(Freq < 1 ~ "<1", Freq > 1 ~ as.character(round(Freq, 0)), TRUE ~ "")) %>%
    arrange(Team, order) %>% mutate(Season = season, Round = round)
}

# v1 combine_finals_sims()$sims_combined columns.
v2_sims_combined <- function(sr, season, round, elo_long, form, od = NULL) {
  last <- elo_long %>% ungroup() %>% group_by(Team) %>% slice_max(Game, n = 1, with_ties = FALSE) %>%
    ungroup() %>% transmute(Team, elo.old = ELO_pre, elo = ELO, elo.change = ELO - ELO_pre)
  sr$summary %>%
    transmute(Team, Season = season, Round = round, Margin, Wins, Perc, Top.10, Top.4, Top.2, Top.1,
              win_league, make_gf, make_prelim, make_semis, make_qf_ef, make_finals) %>%
    left_join(last, by = "Team") %>%
    mutate(across(where(is.numeric), ~ replace_na(., 0))) %>%
    left_join(form, by = "Team") %>%
    mutate(Form = coalesce(Form, "0-0")) %>%
    { if (is.null(od)) . else left_join(., od, by = "Team") }
}

v2_form <- function(played_hna, teams) {
  lad <- actual_ladder(played_hna, teams)
  lad %>% transmute(Team = team, Form = ifelse(draws > 0, paste0(wins, "-", losses, "-", draws),
                                              paste0(wins, "-", losses)))
}

# ── Writer ───────────────────────────────────────────────────────────────────
# o: list with results, elo, predictions (or NULL), sims (simulate_season
# output or NULL), season, current_round, sims_round, form, ongoing,
# season_complete, updated (POSIXct), game_dat.
write_v2_outputs <- function(o, out_dir = V2_OUT_DIR, raw_dir = out_dir) {
  for (d in unique(c(out_dir, raw_dir))) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  fp <- function(f) file.path(out_dir, f)
  rp <- function(f) file.path(raw_dir, f)   # v1's raw-data files
  write_rds(list(results = o$results, elo = o$elo, predictions = o$predictions), rp("AFLM.rds"), compress = "bz")
  write_csv(o$results, fp("AFLM_results.csv"))
  write_csv(o$elo, fp("AFLM_elo.csv"))
  if (raw_dir != out_dir) write_csv(o$elo, rp("AFLM_elo.csv"))
  write_csv(v2_current_elo(o$elo, o$updated, o$od), rp("current_elo.csv"))
  stamp <- format(o$updated, "%Y-%m-%d %H:%M")
  if (!o$season_complete && !is.null(o$predictions)) {
    write_csv(o$predictions, rp("predictions.csv"))
    write_csv(o$predictions %>% select(Season, round = Round.Number, Date, Home.Team, Away.Team,
                                       Probability, Prediction), rp("predictions_new.csv"))
    write_csv(o$predictions, fp("AFLM_predictions.csv"))
    if (nrow(o$predictions))
      v2_update_pred_history(fp(sprintf("AFLM_predictions_history_%d.csv", max(o$predictions$Season))),
                             o$predictions, o$results, o$game_dat, o$current_round, stamp)
  }
  if (!o$season_complete && !is.null(o$sims)) {
    sr <- o$sims
    past <- if (file.exists(rp("AFLM_sims.rds"))) read_rds(rp("AFLM_sims.rds")) else NULL
    summ <- v2_sim_summary(sr, o$season, o$current_round)
    all <- v2_sim_data_all(sr)
    cnt <- v2_sim_count(all, summ, sr$n_sims, o$season, o$current_round)
    if (!is.null(past)) {
      summ <- past$sim_data_summary %>% filter(!(Round == o$current_round & Season == o$season)) %>% bind_rows(summ)
      cnt <- past$simCount %>% filter(!(Round == o$current_round & Season == o$season)) %>% bind_rows(cnt)
    }
    write_rds(list(sim_data_summary = summ, sim_data_all = all, simCount = cnt), rp("AFLM_sims.rds"), compress = "bz")
    write_csv(summ, rp("AFLM_sims_summary.csv"))
    write_csv(cnt, rp("AFLM_sims_positions.csv"))
    comb <- v2_sims_combined(sr, o$season, o$sims_round, o$elo, o$form, o$od)
    write_csv(comb, fp("AFLM_sims_combined.csv"))
    new <- comb %>% mutate(Updated = o$updated)
    hp <- fp("AFLM_sims_history.csv")
    if (file.exists(hp)) {
      ex <- read_csv(hp, show_col_types = FALSE,
                     col_types = cols(Season = col_double(), Round = col_double(), Margin = col_double(),
                                      .default = col_guess()))
      ex <- ex %>% filter(!(Season == unique(new$Season) & Round == unique(new$Round)))
      new <- bind_rows(ex, new)
    }
    write_csv(new, hp)
    write_csv(data.frame(home_away_ongoing = o$ongoing), fp("AFLM_home_away_ongoing.csv"))
  }
  invisible(out_dir)
}

# Monash gauss / normal / info tables from a v2 predictions.csv: the same
# shape as scripts/weekly_monash_tips.R builds (Home, Away, Margin, Std. Dev.,
# Probability), with the per-game predicted SD instead of a flat 40. Nothing
# is submitted from here.
monash_table_v2 <- function(path = file.path(V2_OUT_DIR, "predictions.csv")) {
  round_fnc <- function(x) ifelse(abs(x) > 1, round(x), ifelse(x < 0, floor(x), ceiling(x)))
  read_csv(path, show_col_types = FALSE) %>%
    filter(Round.Number == min(Round.Number)) %>%
    transmute(Home = Home.Team, Away = Away.Team, Margin = round_fnc(Prediction),
              `Std. Dev.` = Margin.SD, Probability)
}
