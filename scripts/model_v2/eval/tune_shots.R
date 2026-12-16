# scripts/model_v2/eval/tune_shots.R
#
# Tune the shots-ratings model on walk-forward (by round) log loss over
# 2000-2016 only. 2017-2026 are never looked at here.
#
# Run: Rscript scripts/model_v2/eval/tune_shots.R <config> [<config> ...]
# Configs: main, venue_v1, venue_both, points, no_conv, team_conv, combined, adaptive_hga
# Phase 1b: vpv_venue, vpv_state, vpv_venue_state, totals, tails_gamma,
#   tails_invgamma, dist_normal, dist_gamma, dist_invgamma, vpv_mae, vpv_team,
#   then (in order) p1b_totals -> p1b_final -> p1b_sims
#   (see PHASE1B_CONFIGS below)
# Writes data_files/model_v2/tuning/shots_<config>.json with the tuned
# parameters, the 2000-2016 objective and the optimiser's report.
#
# A config can start from another config's tuned parameters (`base`): those
# are fixed unless re-listed in `tune`, and they are the starting values of
# any parameter that is re-tuned. `objective` is "log_loss" (default) or
# "score_rmse" (walk-forward RMSE of each team's predicted score, points:
# the harness's score_rmse), which is what the totals parameters are tuned
# on.
#
# Uses the analytic (normal) probability from sr_fast_backtest(), which has
# the same mean and variance as the simulator; the harness runs then use the
# simulator with these parameters.

source(here::here("scripts", "model_v2", "eval", "harness.R"))
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))

TUNE_SEASONS <- 2000:2016

# name = list(fixed = <params>, tune = list(param = c(start, lower, upper)))
shot_tuning <- list(
  k = c(0.10, 0.02, 0.30), carry = c(0.70, 0.30, 1.00),
  expansion = c(3, 0, 8), mu_alpha = c(0.01, 0.001, 0.05),
  var_scale = c(1, 0.7, 1.6), k_final = c(1, 0, 2.5)
)
travel_tuning <- list(hga = c(1.5, -2, 5), b_km = c(0, -2, 2),
                      b_tz = c(0, -2, 2), b_rest = c(0, -0.5, 0.5))

TUNE_CONFIGS <- list(
  main       = list(fixed = list(venue = "travel"),
                    tune = c(shot_tuning, travel_tuning)),
  venue_v1   = list(fixed = list(venue = "v1"),
                    tune = c(shot_tuning, list(hga = c(0.5, -2, 5), v_exp = c(1, 0, 4)))),
  venue_both = list(fixed = list(venue = "both"),
                    tune = c(shot_tuning, travel_tuning, list(v_exp = c(0.5, 0, 4)))),
  no_conv    = list(fixed = list(venue = "travel", conv_layer = FALSE),
                    tune = c(shot_tuning, travel_tuning)),
  team_conv  = list(fixed = list(venue = "travel"),
                    tune = c(shot_tuning, travel_tuning,
                             list(conv_team_w = c(0.3, 0, 1),
                                  conv_team_alpha = c(0.02, 0.002, 0.1)))),
  # venue (a)+(b) with team-level conversion: added after the single-change
  # configs, still tuned on 2000-2016 only.
  combined   = list(fixed = list(venue = "both"),
                    tune = c(shot_tuning, travel_tuning,
                             list(v_exp = c(0.8, 0, 4), conv_team_w = c(0.5, 0, 1),
                                  conv_team_alpha = c(0.03, 0.002, 0.1)))),
  # combined + an adaptive (drifting) home advantage, added after the
  # combined run showed a constant home term over-rates home teams from 2012.
  # Tuning sets hga_alpha to 0: it doesn't help on 2000-2016.
  adaptive_hga = list(fixed = list(venue = "both"),
                    tune = c(shot_tuning, travel_tuning,
                             list(v_exp = c(0.87, 0, 4), conv_team_w = c(0.65, 0, 1),
                                  conv_team_alpha = c(0.028, 0.002, 0.1),
                                  hga_alpha = c(0.002, 0, 0.02)))),
  points     = list(fixed = list(venue = "travel", unit = "points"),
                    tune = list(k = c(0.10, 0.02, 0.30), carry = c(0.70, 0.30, 1.00),
                                expansion = c(10, 0, 30), mu_alpha = c(0.01, 0.001, 0.05),
                                var_scale = c(0.8, 0.4, 1.6), k_final = c(1, 0, 2.5),
                                hga = c(5, -8, 18), b_km = c(0, -8, 8),
                                b_tz = c(0, -8, 8), b_rest = c(0, -2, 2)))
)

# ── Phase 1b configs (venue values, totals, tails) ──────────────────────────
# All tuned on 2000-2016 only, with nothing from 2017-2026 used for tuning
# or for choosing between configs.
vpv_tuning <- list(vpv_w = c(0.15, 0, 1), vpv_n0 = c(10, 0.5, 60),
                   vpv_decay = c(0.8, 0.3, 1))
combined_tune <- TUNE_CONFIGS$combined$tune
totals_tuning <- list(mu_alpha = c(0.0014, 0.0002, 0.05), mu_reset = c(0.3, 0, 1),
                      conv_alpha = c(0.005, 0.0005, 0.05))
tails_tuning <- function(start_shape) list(var_scale = c(1, 0.6, 1.6),
                                          tail_shape = c(start_shape, 1.2, 60))

PHASE1B_CONFIGS <- list(
  # 1. Venue Performance Values on top of combined: every log-loss
  #    parameter re-tuned jointly with the VPV's weight, shrinkage and decay.
  vpv_venue       = list(base = "combined", fixed = list(vpv = "venue"),
                         tune = c(combined_tune, vpv_tuning)),
  vpv_state       = list(base = "combined", fixed = list(vpv = "state"),
                         tune = c(combined_tune, vpv_tuning)),
  vpv_venue_state = list(base = "combined", fixed = list(vpv = "venue_state"),
                         tune = c(combined_tune, vpv_tuning)),
  # Added after the held-out bias tables had been seen (Carlton +6 and
  # Geelong -6 in both windows, untouched by any ground-keyed VPV): values
  # keyed on the nominal home / away label (per-team home advantage and
  # away penalty). Reported as a flagged variant; not part of choose_vpv().
  vpv_home_away   = list(base = "vpv_state", fixed = list(vpv = "home_away"),
                         tune = c(combined_tune, vpv_tuning)),
  # Diagnostic, added after vpv_state came out best with fast decay and
  # almost no shrinkage: one value per team for every venue (pure residual
  # "form", no venue in it), to see how much of the VPV gain is venue-specific.
  # Not a candidate for the final config. Starts from vpv_state's values (a
  # start from combined's stalls at vpv_w ~ 0.15, n0 ~ 10).
  vpv_team        = list(base = "vpv_state", fixed = list(vpv = "team"),
                         tune = c(combined_tune, vpv_tuning)),
  # 1b. Sensitivity, added after the log-loss tunings above set vpv_w to ~0
  #     (before any VPV run was scored on 2017-2026): per-venue VPVs (the
  #     MoS form) with only their own three parameters tuned on 2000-2016
  #     walk-forward margin MAE, everything else as combined.
  vpv_mae         = list(base = "combined", objective = "margin_mae",
                         fixed = list(vpv = "venue"),
                         tune = list(vpv_w = c(0.2, 0, 1), vpv_n0 = c(12, 0.5, 60),
                                     vpv_decay = c(0.8, 0.3, 1))),
  # 2. Totals on combined: only the scoring-level parameters, on score RMSE.
  totals          = list(base = "combined", objective = "score_rmse",
                         tune = totals_tuning),
  # 3. Fat-tailed margins on combined: var_scale and the mixture shape only.
  tails_gamma     = list(base = "combined", fixed = list(tail_mix = "gamma"),
                         tune = tails_tuning(4)),
  tails_invgamma  = list(base = "combined", fixed = list(tail_mix = "invgamma"),
                         tune = tails_tuning(6)),
  # 3b. The same, tuned on the log density of the actual score pair instead
  #     (the whole distribution, not just P(win)); var_scale alone is the
  #     no-mixture reference. These pick the distribution for the sims.
  dist_normal     = list(base = "combined", objective = "score_logdens",
                         tune = list(var_scale = c(1, 0.6, 1.6))),
  dist_gamma      = list(base = "combined", objective = "score_logdens",
                         fixed = list(tail_mix = "gamma"), tune = tails_tuning(4)),
  dist_invgamma   = list(base = "combined", objective = "score_logdens",
                         fixed = list(tail_mix = "invgamma"), tune = tails_tuning(6)),
  # Final, in order: the best VPV grouping (chosen on 2000-2016 log loss
  # among vpv_venue / vpv_state / vpv_venue_state), then its totals on score
  # RMSE, then every log-loss parameter re-tuned with the totals fixed and
  # the tail mixture chosen in step 3 (also on 2000-2016 log loss).
  # p1b_totals' base is filled in by choose_vpv().
  p1b_totals      = list(base = NA, objective = "score_rmse",
                         tune = totals_tuning),
  p1b_final       = list(base = "p1b_totals", fixed = list(tail_mix = NA),
                         tune = c(combined_tune[setdiff(names(combined_tune), "mu_alpha")],
                                  vpv_tuning, list(tail_shape = c(6, 1.2, 60)))),
  # The simulation distribution for Phase 3: p1b_final's means, with the
  # width (and the tail mixture, if step 3b adopts one) tuned on the score
  # log density over 2000-2016.
  p1b_sims        = list(base = "p1b_final", objective = "score_logdens",
                         fixed = list(tail_mix = NA),
                         tune = list(var_scale = c(1.09, 0.6, 1.6), tail_shape = c(35, 1.2, 60)))
)
TUNE_CONFIGS <- c(TUNE_CONFIGS, PHASE1B_CONFIGS)

# 3c. One coherent distribution, added after the 2000-2016 diagnostics
# showed why log loss and the score density want different widths: the
# actual margin regresses on the predicted one with slope 1.07 there, so the
# narrow var_scale (0.84) sharpens P(win) to make up for slightly compressed
# means. Here the location is fixed instead (`stretch`, tuned on log loss)
# and the width is tuned on the score density, alternating until both stop
# moving. Rule set before any run on 2017-2026: this replaces p1b_final as
# the recommended backbone if its 2000-2016 log loss is within 0.0001 of
# p1b_final's.
ALTERNATING_CONFIGS <- list(
  p1b_coherent = list(base = "p1b_final", rounds = 4,
                      steps = list(list(objective = "log_loss", tune = list(stretch = c(1.07, 0.9, 1.3))),
                                   list(objective = "score_logdens",
                                        tune = list(var_scale = c(1.09, 0.6, 1.6)))))
)

tune_alternating <- function(config, prep) {
  cfg <- ALTERNATING_CONFIGS[[config]]
  pars <- tuned_params(cfg$base)
  t0 <- Sys.time(); hist <- list()
  for (r in seq_len(cfg$rounds)) for (st in cfg$steps) {
    nm <- names(st$tune); b <- st$tune[[1]]
    fobj <- switch(st$objective, log_loss = sr_fast_loss, score_logdens = sr_fast_logdens)
    start <- pars[[nm]] %||% b[1]
    o <- optimize(function(x) fobj(prep, modifyList(pars, setNames(list(x), nm)), TUNE_SEASONS),
                  c(b[2], b[3]), tol = 1e-4)
    pars[[nm]] <- o$minimum
    hist[[length(hist) + 1]] <- tibble(round = r, param = nm, value = o$minimum,
                                       objective = st$objective, value_obj = o$objective)
  }
  tuned <- lapply(cfg$steps, function(st) pars[[names(st$tune)]])
  names(tuned) <- vapply(cfg$steps, function(st) names(st$tune), "")
  list(config = config, base = cfg$base, fixed = pars[setdiff(names(pars), names(tuned))],
       tuned = tuned, objective = "alternating: stretch on log_loss, var_scale on score_logdens",
       objective_value = sr_fast_loss(prep, pars, TUNE_SEASONS),
       log_loss = sr_fast_loss(prep, pars, TUNE_SEASONS),
       score_rmse = sr_fast_rmse(prep, pars, TUNE_SEASONS),
       score_logdens = sr_fast_logdens(prep, pars, TUNE_SEASONS),
       margin_mae = sr_fast_mae(prep, pars, TUNE_SEASONS),
       history = bind_rows(hist),
       minutes = as.numeric(difftime(Sys.time(), t0, units = "mins")), evals = NA,
       seasons = range(TUNE_SEASONS))
}

# The choices made on 2000-2016 tuning loss (never on test seasons).
best_tuned <- function(configs) {
  l <- vapply(configs, function(cfg) {
    path <- v2_data_dir("tuning", paste0("shots_", cfg, ".json"))
    if (!file.exists(path)) return(NA_real_)
    jsonlite::read_json(path)$objective_value %||% jsonlite::read_json(path)$log_loss
  }, 0)
  if (all(is.na(l))) stop("tune ", paste(configs, collapse = ", "), " first")
  names(which.min(l))
}
choose_vpv <- function() sub("^vpv_", "", best_tuned(c("vpv_venue", "vpv_state", "vpv_venue_state")))
choose_tail <- function() {
  tl <- best_tuned(c("tails_gamma", "tails_invgamma"))
  # a mixture is only adopted if it beats combined's tuning loss
  if (jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", tl, ".json")))$log_loss >=
      jsonlite::read_json(v2_data_dir("tuning", "shots_combined.json"))$log_loss) return("none")
  sub("^tails_", "", tl)
}

# Step 3b: a mixture is adopted for the sims only if it beats the plain
# (width-tuned) distribution's 2000-2016 score log density by more than
# 0.001 nats a game (~3 nats over the window). Set before the 3b harness
# runs were looked at; the fast-path tunings were already known (gain
# ~0.0001).
choose_dist <- function() {
  ld <- function(cfg) jsonlite::read_json(v2_data_dir("tuning", paste0("shots_", cfg, ".json")))$objective_value
  mix <- best_tuned(c("dist_gamma", "dist_invgamma"))
  if (ld("dist_normal") - ld(mix) > 0.001) sub("^dist_", "", mix) else "none"
}

resolve_config <- function(config) {
  cfg <- TUNE_CONFIGS[[config]]
  if (identical(config, "p1b_totals")) cfg$base <- paste0("vpv_", choose_vpv())
  if (identical(config, "p1b_final")) {
    cfg$fixed$tail_mix <- choose_tail()
    if (cfg$fixed$tail_mix == "none") cfg$tune$tail_shape <- NULL
    else {
      # start the shape from the step-3 tuning of that mixture
      tp <- tuned_params(paste0("tails_", cfg$fixed$tail_mix))
      cfg$tune$tail_shape[1] <- tp$tail_shape
    }
  }
  if (identical(config, "p1b_sims")) {
    cfg$fixed$tail_mix <- choose_dist()
    if (cfg$fixed$tail_mix == "none") cfg$tune$tail_shape <- NULL
  }
  base <- if (!is.null(cfg$base)) tuned_params(cfg$base) else list()
  cfg$fixed <- modifyList(base, cfg$fixed %||% list())
  # start re-tuned parameters from the base's values, inside the bounds
  for (nm in intersect(names(cfg$tune), names(base))) {
    b <- cfg$tune[[nm]]
    cfg$tune[[nm]][1] <- min(max(base[[nm]], b[2]), b[3])
  }
  cfg$objective <- cfg$objective %||% "log_loss"
  cfg
}

tune_shots <- function(config, prep, maxit = 200) {
  cfg <- resolve_config(config)
  nm <- names(cfg$tune)
  start <- vapply(cfg$tune, `[`, 0, 1)
  lo <- vapply(cfg$tune, `[`, 0, 2)
  hi <- vapply(cfg$tune, `[`, 0, 3)
  scale <- pmax(hi - lo, 1e-3)
  n_eval <- 0
  fobj <- switch(cfg$objective, log_loss = sr_fast_loss, score_rmse = sr_fast_rmse,
                 score_logdens = sr_fast_logdens, margin_mae = sr_fast_mae)
  obj <- function(x) {
    n_eval <<- n_eval + 1
    pars <- modifyList(cfg$fixed, as.list(setNames(lo + x * scale, nm)))
    fobj(prep, pars, TUNE_SEASONS)
  }
  t0 <- Sys.time()
  # Optimise on [0, 1]-scaled parameters with bounds.
  fit <- optim((start - lo) / scale, obj, method = "L-BFGS-B",
               lower = 0, upper = 1,
               control = list(maxit = maxit, factr = 1e9, ndeps = rep(1e-3, length(nm))))
  best <- setNames(lo + fit$par * scale, nm)
  fixed <- cfg$fixed[setdiff(names(cfg$fixed), nm)]
  pars <- modifyList(cfg$fixed, as.list(best))
  list(config = config, base = cfg$base, fixed = fixed, tuned = as.list(best),
       objective = cfg$objective, objective_value = fit$value,
       start_objective = obj((start - lo) / scale),
       # both objectives at the tuned parameters, 2000-2016
       log_loss = sr_fast_loss(prep, pars, TUNE_SEASONS),
       score_rmse = sr_fast_rmse(prep, pars, TUNE_SEASONS),
       score_logdens = sr_fast_logdens(prep, pars, TUNE_SEASONS),
       start_loss = if (cfg$objective == "log_loss") obj((start - lo) / scale) else NA,
       evals = n_eval, convergence = fit$convergence, message = fit$message,
       minutes = as.numeric(difftime(Sys.time(), t0, units = "mins")),
       seasons = range(TUNE_SEASONS))
}

tuned_params <- function(config) {
  path <- v2_data_dir("tuning", paste0("shots_", config, ".json"))
  if (!file.exists(path)) stop("no tuned parameters for ", config, ": run tune_shots.R")
  t <- jsonlite::read_json(path, simplifyVector = TRUE)
  modifyList(t$fixed, t$tuned)
}

if (sys.nframe() == 0) {
  configs <- commandArgs(trailingOnly = TRUE)
  if (!length(configs)) configs <- names(TUNE_CONFIGS)
  m <- read_cache(v2_data_dir("matches.parquet"))
  prep <- sr_prepare(m)
  dir.create(v2_data_dir("tuning"), showWarnings = FALSE)
  for (cfg in configs) {
    res <- if (cfg %in% names(ALTERNATING_CONFIGS)) tune_alternating(cfg, prep) else tune_shots(cfg, prep)
    jsonlite::write_json(res, v2_data_dir("tuning", paste0("shots_", cfg, ".json")),
                         auto_unbox = TRUE, pretty = TRUE, digits = 8)
    cat(cfg, ":", res$objective, round(as.numeric(res$start_objective %||% res$start_loss %||% NA), 5), "->",
        round(res$objective_value %||% res$log_loss, 5),
        "in", res$evals, "evals,", round(res$minutes, 1), "min\n")
    print(unlist(res$tuned), digits = 4)
  }
}
