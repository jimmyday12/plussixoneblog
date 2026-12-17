# scripts/model_v2/sims/validate_sims.R
#
# Phase 3 checks of the season simulation.
#
#   fit       sims_strength_fit(): the strength-uncertainty curve, 2000-2016 only
#             -> tuning/sims_strength.json
#   validate  sims from cut-offs (season start, rounds 6, 12, 18) in 2017-2026
#             against the final ladders and premiers: calibration of top-8,
#             top-4, minor premiership and premiership probabilities, Brier
#             and log loss, with and without strength uncertainty
#             -> data_files/model_v2/sims/validation_<label>.parquet
#   replay    2026 from every 3rd round: mean wins and rank vs the final ladder
#   report    docs/model-v2/phase3-sims-results.md
#
# Run: Rscript scripts/model_v2/sims/validate_sims.R [fit] [validate] [replay] [report]

source(here::here("scripts", "model_v2", "sims", "season_sims.R"))

SIMS_DIR <- v2_data_dir("sims")
VAL_SEASONS <- 2017:2026
VAL_CUTS <- c(0, 6, 12, 18)    # H&A rounds completed at the cut-off

# Cut-off date at which `done` H&A rounds of `season` are complete: the first
# game of the (done + 1)-th H&A round (by round_index, so an Opening Round counts).
cutoff_date <- function(matches, season, done) {
  r <- matches %>% filter(.data$season == !!season, !is_final) %>%
    group_by(round_index) %>% summarise(d = min(date), .groups = "drop") %>% arrange(round_index)
  r$d[min(done + 1, nrow(r))]
}

# ── Fit (2000-2016) ──────────────────────────────────────────────────────────
# At every H&A round cut-off of 2000-2016, predict each remaining H&A game of
# the season from the cut-off state (Layer A, no updating), and take each
# team's mean shot-margin residual over its remaining games. Its variance
# across teams, minus the within-team noise (s^2 / n), estimates the variance
# of a team's strength error that stays constant over the rest of the season,
# which is what simulate_season() draws. Then sd^2 = a + b x games left (WLS).
sims_strength_fit <- function(seasons = 2000:2016, write = TRUE) {
  m <- read_cache(v2_data_dir("matches.parquet"))
  e <- v2_engine(modifyList(v2_prod_params(), list(lineup = "none")), load_travel())
  rows <- list()
  for (s in seasons) {
    rk <- m %>% filter(season == s, !is_final) %>% distinct(round_index) %>% arrange(round_index)
    for (done in seq_len(nrow(rk)) - 1) {
      cut <- cutoff_date(m, s, done)
      e$advance(m %>% filter(!is.na(result), date < cut))
      rem <- m %>% filter(season == s, !is_final, date >= cut)
      if (nrow(rem) < 18) next
      mo <- e$moments(rem, list(lineup = "none"))
      res <- (rem$home_goals + rem$home_behinds - (rem$away_goals + rem$away_behinds)) / mo$len -
        (mo$mh - mo$ma) / mo$len
      tm <- bind_rows(tibble(team = rem$home_team, r = res), tibble(team = rem$away_team, r = -res)) %>%
        group_by(team) %>% summarise(n = n(), mr = mean(r), s2 = var(r), .groups = "drop") %>%
        filter(n >= 2)
      rows[[length(rows) + 1]] <- tibble(season = s, done = done, n_left = 2 * nrow(rem) / n_distinct(tm$team),
                                         n_teams = nrow(tm),
                                         var_mean = var(tm$mr), noise = mean(tm$s2 / tm$n))
    }
    message("strength fit: ", s)
  }
  d <- bind_rows(rows) %>% mutate(est = var_mean - noise)
  fit <- lm(est ~ n_left, data = d, weights = n_teams)
  out <- list(a = unname(coef(fit)[1]), b = unname(coef(fit)[2]), seasons = range(seasons),
              n_cutoffs = nrow(d), written = as.character(Sys.Date()),
              note = "sd^2 (shots of margin) = a + b x mean H&A games left per team; fitted on 2000-2016")
  if (write) {
    jsonlite::write_json(out, SIMS_STRENGTH_JSON, auto_unbox = TRUE, pretty = TRUE, digits = 8)
    write_cache(d, file.path(SIMS_DIR, "strength_fit.parquet"))
  }
  out
}

# ── Validation (2017-2026) ───────────────────────────────────────────────────
season_outcomes <- function(m, s) {
  ss <- m %>% filter(season == s)
  teams <- sort(unique(c(ss$home_team, ss$away_team)))
  lad <- actual_ladder(ss %>% filter(!is_final), teams)
  gf <- ss %>% filter(is_grand_final)
  premier <- if (nrow(gf)) ifelse(gf$home_points > gf$away_points, gf$home_team, gf$away_team) else NA
  lad %>% transmute(season = s, Team = team, act_wins = wins + 0.5 * draws, act_rank = rank,
                    act_perc = perc, premier = Team %in% premier)
}

validate_sims <- function(seasons = VAL_SEASONS, cuts = VAL_CUTS, n_sims = 4000,
                          uncertainty = TRUE, label = "main", params = NULL) {
  m <- read_cache(v2_data_dir("matches.parquet"))
  # params: another configuration to validate (e.g. the list adjustment); default production
  e <- v2_engine(modifyList(params %||% v2_prod_params(), list(lineup = "none")), load_travel())
  out <- list()
  for (s in seasons) {
    oc <- season_outcomes(m, s)
    for (done in cuts) {
      r <- sims_at_cutoff(e, m, s, cutoff_date(m, s, done), n_sims = n_sims, uncertainty = uncertainty)
      out[[length(out) + 1]] <- r$summary %>% mutate(season = s, done = done, sd = r$sd) %>%
        left_join(oc, by = c("season", "Team"))
    }
    message("validate ", label, ": ", s)
  }
  v <- bind_rows(out)
  write_cache(v, file.path(SIMS_DIR, sprintf("validation_%s.parquet", label)))
  v
}

# Scores for each event: Brier, log loss, and the calibration table.
EVENTS <- c(top8 = "Top.8", top4 = "Top.4", minor = "Top.1", premier = "win_league")
event_frame <- function(v) {
  bind_rows(
    v %>% transmute(season, done, Team, event = "top8", p = Top.8, y = act_rank <= 8),
    v %>% transmute(season, done, Team, event = "top4", p = Top.4, y = act_rank <= 4),
    v %>% transmute(season, done, Team, event = "minor", p = Top.1, y = act_rank == 1),
    v %>% transmute(season, done, Team, event = "premier", p = win_league, y = premier))
}
event_scores <- function(v) {
  event_frame(v) %>% mutate(pc = pmin(pmax(p, 1e-4), 1 - 1e-4)) %>%
    group_by(event, done) %>%
    summarise(n = n(), brier = mean((p - y)^2),
              logloss = mean(-(y * log(pc) + (1 - y) * log(1 - pc))),
              mean_p = mean(p), rate = mean(y), .groups = "drop")
}
calibration <- function(v, breaks = c(0, 0.05, 0.2, 0.4, 0.6, 0.8, 0.95, 1)) {
  event_frame(v) %>% mutate(bin = cut(p, breaks, include.lowest = TRUE)) %>%
    group_by(event, bin) %>%
    summarise(n = n(), mean_p = mean(p), observed = mean(y), .groups = "drop")
}

# ── 2026 replay ──────────────────────────────────────────────────────────────
replay_2026 <- function(cuts = seq(0, 24, 3), n_sims = 4000) {
  m <- read_cache(v2_data_dir("matches.parquet"))
  e <- v2_engine(modifyList(v2_prod_params(), list(lineup = "none")), load_travel())
  oc <- season_outcomes(m, 2026)
  out <- lapply(cuts, function(done) {
    r <- sims_at_cutoff(e, m, 2026, cutoff_date(m, 2026, done), n_sims = n_sims)
    r$summary %>% mutate(done = done, sd = r$sd)
  })
  v <- bind_rows(out) %>% left_join(oc %>% select(-season), by = "Team")
  write_cache(v, file.path(SIMS_DIR, "replay_2026.parquet"))
  v
}

# ── Report ───────────────────────────────────────────────────────────────────
md_table <- function(df, digits = 3) {
  df <- df %>% mutate(across(where(is.numeric), ~ round(.x, digits)))
  c(paste("|", paste(names(df), collapse = " | "), "|"),
    paste("|", paste(rep("---", ncol(df)), collapse = " | "), "|"),
    apply(df, 1, function(r) paste("|", paste(r, collapse = " | "), "|")))
}

sims_report <- function(path = here::here("docs", "model-v2", "phase3-sims-results.md")) {
  rd <- function(nm) read_cache(file.path(SIMS_DIR, nm))
  j <- jsonlite::read_json(SIMS_STRENGTH_JSON, simplifyVector = TRUE)
  fitd <- rd("strength_fit.parquet")
  v <- rd("validation_main.parquet"); v0 <- rd("validation_nounc.parquet")
  sc <- event_scores(v) %>% left_join(event_scores(v0) %>% select(event, done, brier0 = brier, logloss0 = logloss),
                                      by = c("event", "done"))
  overall <- bind_rows(event_frame(v) %>% mutate(run = "with uncertainty"),
                       event_frame(v0) %>% mutate(run = "no uncertainty")) %>%
    mutate(pc = pmin(pmax(p, 1e-4), 1 - 1e-4)) %>%
    group_by(run, event) %>%
    summarise(n = n(), brier = mean((p - y)^2), logloss = mean(-(y * log(pc) + (1 - y) * log(1 - pc))),
              .groups = "drop")
  wins <- v %>% group_by(done) %>%
    summarise(wins_mae = mean(abs(Wins - act_wins)), wins_rmse = sqrt(mean((Wins - act_wins)^2)),
              rank_mae = mean(abs(mean_rank - act_rank)), perc_mae = mean(abs(Perc - act_perc)),
              sd_shots = mean(sd), .groups = "drop")
  rp <- rd("replay_2026.parquet")
  rp_sum <- rp %>% group_by(done) %>%
    summarise(wins_mae = mean(abs(Wins - act_wins)), rank_mae = mean(abs(mean_rank - act_rank)),
              top10_brier = mean((Top.10 - (act_rank <= 10))^2),
              premier_p = sum(win_league * premier), .groups = "drop")
  last <- rp %>% filter(done == 12) %>% arrange(act_rank) %>%
    transmute(Team, act_rank, act_wins, mean_rank, Wins, Perc, act_perc, Top.10, Top.4, win_league)
  lines <- c(
    "# Phase 3: season simulation results (generated)",
    "",
    sprintf("Generated by `scripts/model_v2/sims/validate_sims.R report` on %s. Method and discussion: `phase3-sims-and-outputs.md`.", Sys.Date()),
    "",
    "## Strength uncertainty (fitted on 2000-2016)",
    "",
    sprintf("sd^2 = %.3f + %.4f x games left (shots of margin), from %d cut-offs.", j$a, j$b, j$n_cutoffs),
    "",
    md_table(fitd %>% group_by(bucket = cut(n_left, c(-Inf, 5, 10, 15, 20, Inf))) %>%
               summarise(cutoffs = n(), n_left = mean(n_left), var_team_means = mean(var_mean),
                         noise = mean(noise), est = mean(est), .groups = "drop") %>%
               mutate(bucket = as.character(bucket))),
    "",
    "## Calibration, 2017-2026 (cut-offs at season start and after rounds 6, 12, 18)",
    "",
    "Overall, every cut-off pooled:",
    "",
    md_table(overall, 4),
    "",
    "By cut-off (`brier0` / `logloss0`: the same sims with no strength uncertainty):",
    "",
    md_table(sc, 4),
    "",
    "Calibration table (with uncertainty, all cut-offs):",
    "",
    md_table(calibration(v) %>% mutate(bin = as.character(bin)), 3),
    "",
    "Mean wins, ladder position and percentage against the final ladder:",
    "",
    md_table(wins, 3),
    "",
    "## 2026 replay",
    "",
    "Sims from the start of each 3rd round against the final 2026 ladder (`premier_p`: probability given to the eventual premier):",
    "",
    md_table(rp_sum, 3),
    "",
    "After round 12:",
    "",
    md_table(last, 3))
  writeLines(lines, path)
  invisible(path)
}

if (sys.nframe() == 0) {
  a <- commandArgs(trailingOnly = TRUE)
  if (!length(a)) a <- c("fit", "validate", "replay", "report")
  dir.create(SIMS_DIR, showWarnings = FALSE, recursive = TRUE)
  if ("fit" %in% a) str(sims_strength_fit())
  if ("validate" %in% a) {
    validate_sims(label = "main")
    validate_sims(label = "nounc", uncertainty = FALSE)
  }
  if ("replay" %in% a) replay_2026()
  if ("report" %in% a) sims_report()
}
