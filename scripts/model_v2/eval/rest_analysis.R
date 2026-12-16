# scripts/model_v2/eval/rest_analysis.R
#
# Phase 1c, experiment 3a: descriptive look at days' break and fatigue,
# 2000-2016 ONLY (the tuning window). Nothing from 2017-2026 is read here.
#
# The residual is the p1b_final walk-forward margin residual with its linear
# rest term switched off (b_rest = 0, everything else as tuned), so the
# tables show the whole break effect the backbone is missing, not what is
# left after the -0.08 shots/day term. Per team-game:
#   resid = (team's actual margin) - (team's predicted mean margin), points
# Every game appears twice (once per team), so a table keyed on one team's
# break is antisymmetric when keyed on the difference between the teams.
# Intervals: 90%, bootstrap by round (season x round blocks).
#
# Run: Rscript scripts/model_v2/eval/rest_analysis.R   (prints the tables)

source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))
source(here::here("scripts", "model_v2", "eval", "tune_shots.R"))

REST_SEASONS <- 2000:2016

break_bucket <- function(d) {
  cut(d, c(-Inf, 5, 6, 7, 9, 13, Inf), labels = c("<=5", "6", "7", "8-9", "10-13", "14+"))
}
hours_bucket <- function(h) {
  cut(h, c(-Inf, 132, 144, 156, 168, 180, 216, 312, Inf),
      labels = c("<132h (<5.5d)", "132-144h", "144-156h", "156-168h", "168-180h",
                 "180-216h", "216-312h", ">312h"))
}

# Team-level residual rows for `seasons`, from the fast walk-forward.
rest_residuals <- function(params, seasons = REST_SEASONS, matches = NULL, travel = NULL) {
  matches <- matches %||% read_cache(v2_data_dir("matches.parquet"))
  travel <- travel %||% load_travel()
  prep <- sr_prepare(matches, travel)
  b <- sr_fast_backtest(prep, params, seasons) %>%
    left_join(matches %>% select(game_id, round_number, date), by = "game_id")
  sch <- sr_schedule_features()
  side <- function(home) {
    b %>% transmute(game_id, season, round_number, is_final,
                    team = if (home) home_team else away_team,
                    opp = if (home) away_team else home_team,
                    is_home = home,
                    pred = if (home) mean_margin else -mean_margin,
                    actual = if (home) margin else -margin)
  }
  bind_rows(side(TRUE), side(FALSE)) %>%
    mutate(resid = actual - pred) %>%
    left_join(sch %>% select(-season, -date), by = c("game_id", "team")) %>%
    left_join(sch %>% select(game_id, opp = team, o_brk = brk, o_short = short,
                             o_n_short3 = n_short3, o_days2 = days2,
                             o_post_bye = post_bye, o_short_travel = short_travel),
              by = c("game_id", "opp")) %>%
    mutate(block = paste(season, round_number))
}

# Mean residual by group, with a round-block bootstrap interval.
group_mean_ci <- function(d, group, B = 2000, seed = 2027) {
  d <- d %>% mutate(g = {{ group }}) %>% filter(!is.na(g))
  obs <- d %>% group_by(g) %>%
    summarise(team_games = n(), mean_resid = mean(resid), sd = sd(resid),
              mean_pred = mean(pred), .groups = "drop")
  # block x group sums and counts; a bootstrap draw reweights the blocks
  bk <- factor(d$block); gg <- factor(d$g, levels = as.character(obs$g))
  S <- tapply(d$resid, list(bk, gg), sum); S[is.na(S)] <- 0
  N <- tapply(d$resid, list(bk, gg), length); N[is.na(N)] <- 0
  set.seed(seed)
  bm <- t(replicate(B, {
    w <- tabulate(sample.int(nrow(S), replace = TRUE), nrow(S))
    as.vector(w %*% S) / as.vector(w %*% N)
  }))
  obs %>% mutate(lo = apply(bm, 2, quantile, 0.05, na.rm = TRUE),
                 hi = apply(bm, 2, quantile, 0.95, na.rm = TRUE))
}

# Home-perspective regression of the game residual on schedule differences
# (home minus away), with round-block bootstrap SEs. Used to pre-specify the
# model variants; 2000-2016 only.
rest_regression <- function(r, B = 1000, seed = 2027) {
  g <- r %>% filter(is_home, !is_final) %>%
    mutate(d_short = as.numeric(short) - as.numeric(o_short),
           d_post_bye = as.numeric(post_bye) - as.numeric(o_post_bye),
           d_n_short3 = n_short3 - o_n_short3,
           d_short_travel = as.numeric(short_travel) - as.numeric(o_short_travel),
           d_days2 = pmin(pmax(coalesce(days2 - o_days2, 0), -7), 7),
           d_rest = pmin(pmax(coalesce(brk - o_brk, 0), -7), 7))
  specs <- list(
    linear_days = resid ~ d_rest,
    short = resid ~ d_short,
    short_bye = resid ~ d_short + d_post_bye,
    cumulative = resid ~ d_n_short3 + d_post_bye,
    days2 = resid ~ d_days2 + d_post_bye,
    travel = resid ~ d_short + d_short_travel + d_post_bye,
    all = resid ~ d_short + d_n_short3 + d_short_travel + d_post_bye
  )
  set.seed(seed)
  ub <- unique(g$block)
  boots <- replicate(B, sample(ub, length(ub), replace = TRUE), simplify = FALSE)
  idx <- split(seq_len(nrow(g)), g$block)
  purrr::imap_dfr(specs, function(fm, nm) {
    fit <- lm(fm, data = g)
    bc <- vapply(boots, function(s) coef(lm(fm, data = g[unlist(idx[s]), ])), coef(fit))
    bc <- matrix(bc, nrow = length(coef(fit)))
    tibble(spec = nm, term = names(coef(fit)), estimate = coef(fit),
           se = apply(bc, 1, sd), lo = apply(bc, 1, quantile, 0.05),
           hi = apply(bc, 1, quantile, 0.95), games = nrow(g))
  })
}

rest_tables <- function(params = NULL, B = 2000) {
  params <- params %||% modifyList(tuned_params("p1b_final"), list(b_rest = 0))
  r <- rest_residuals(params)
  stopifnot(all(r$season %in% REST_SEASONS))
  list(
    by_break = group_mean_ci(r, break_bucket(brk), B),
    by_hours = group_mean_ci(r, hours_bucket(hours_rest), B),
    by_break_diff = group_mean_ci(r %>% filter(!is.na(brk), !is.na(o_brk)),
                                  cut(brk - o_brk, c(-Inf, -3, -1, 0, 2, Inf),
                                      labels = c("<=-3", "-2..-1", "0", "+1..+2", ">=+3")), B),
    by_n_short3 = group_mean_ci(r %>% filter(!is.na(brk)), factor(n_short3), B),
    by_n_short3_diff = group_mean_ci(r %>% filter(!is.na(brk), !is.na(o_brk)),
                                     factor(pmin(pmax(n_short3 - o_n_short3, -2), 2)), B),
    by_short_travel = group_mean_ci(r %>% filter(!is.na(brk)),
                                    paste0(if_else(short, "short (<=6d)", "not short"), ", ",
                                           if_else(prev_interstate, "prev game interstate",
                                                   "prev game home state")), B),
    by_bye = group_mean_ci(r %>% filter(!is.na(brk)),
                           case_when(team_bye ~ "after a team bye (round gap)",
                                     post_bye ~ "10+ days, no team bye (league break / finals)",
                                     TRUE ~ "regular break"), B),
    by_days2_diff = group_mean_ci(r %>% filter(!is.na(days2), !is.na(o_days2)),
                                  cut(days2 - o_days2, c(-Inf, -4, -2, 1, 3, Inf),
                                      labels = c("<=-4", "-3..-2", "-1..+1", "+2..+3", ">=+4")), B),
    regression = rest_regression(r),
    residuals = r
  )
}

if (sys.nframe() == 0) {
  t <- rest_tables()
  for (nm in setdiff(names(t), "residuals")) {
    cat("\n##", nm, "\n"); print(as.data.frame(t[[nm]]), digits = 3)
  }
}
