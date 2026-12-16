# scripts/model_v2/eval/tune_shots.R
#
# Tune the shots-ratings model on walk-forward (by round) log loss over
# 2000-2016 only. 2017-2026 are never looked at here.
#
# Run: Rscript scripts/model_v2/eval/tune_shots.R <config> [<config> ...]
# Configs: main, venue_v1, venue_both, points, no_conv, team_conv, combined, adaptive_hga
# Writes data_files/model_v2/tuning/shots_<config>.json with the tuned
# parameters, the 2000-2016 log loss and the optimiser's report.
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

tune_shots <- function(config, prep, maxit = 200) {
  cfg <- TUNE_CONFIGS[[config]]
  nm <- names(cfg$tune)
  start <- vapply(cfg$tune, `[`, 0, 1)
  lo <- vapply(cfg$tune, `[`, 0, 2)
  hi <- vapply(cfg$tune, `[`, 0, 3)
  scale <- pmax(hi - lo, 1e-3)
  n_eval <- 0
  obj <- function(x) {
    n_eval <<- n_eval + 1
    pars <- c(cfg$fixed, as.list(setNames(lo + x * scale, nm)))
    sr_fast_loss(prep, pars, TUNE_SEASONS)
  }
  t0 <- Sys.time()
  # Optimise on [0, 1]-scaled parameters with bounds.
  fit <- optim((start - lo) / scale, obj, method = "L-BFGS-B",
               lower = 0, upper = 1,
               control = list(maxit = maxit, factr = 1e9, ndeps = rep(1e-3, length(nm))))
  best <- setNames(lo + fit$par * scale, nm)
  list(config = config, fixed = cfg$fixed, tuned = as.list(best),
       start_loss = obj((start - lo) / scale), log_loss = fit$value,
       evals = n_eval, convergence = fit$convergence, message = fit$message,
       minutes = as.numeric(difftime(Sys.time(), t0, units = "mins")),
       seasons = range(TUNE_SEASONS))
}

tuned_params <- function(config) {
  path <- v2_data_dir("tuning", paste0("shots_", config, ".json"))
  if (!file.exists(path)) stop("no tuned parameters for ", config, ": run tune_shots.R")
  t <- jsonlite::read_json(path, simplifyVector = TRUE)
  c(t$fixed, t$tuned)
}

if (sys.nframe() == 0) {
  configs <- commandArgs(trailingOnly = TRUE)
  if (!length(configs)) configs <- names(TUNE_CONFIGS)
  m <- read_cache(v2_data_dir("matches.parquet"))
  prep <- sr_prepare(m)
  dir.create(v2_data_dir("tuning"), showWarnings = FALSE)
  for (cfg in configs) {
    res <- tune_shots(cfg, prep)
    jsonlite::write_json(res, v2_data_dir("tuning", paste0("shots_", cfg, ".json")),
                         auto_unbox = TRUE, pretty = TRUE, digits = 8)
    cat(cfg, ": log loss", round(res$start_loss, 5), "->", round(res$log_loss, 5),
        "in", res$evals, "evals,", round(res$minutes, 1), "min\n")
    print(unlist(res$tuned), digits = 4)
  }
}
