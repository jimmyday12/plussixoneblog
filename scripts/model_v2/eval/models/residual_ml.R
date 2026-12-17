# scripts/model_v2/eval/models/residual_ml.R
#
# Residual ML layer on top of the shots-ratings backbone (tidymodels).
#
# The pattern from the plan (§2.6): a rating model as the backbone, then a
# gradient-boosted (or regularised linear) model on the backbone's residual,
# using contextual features. Here:
#   target   = actual margin - backbone expected margin (points)
#   features = the backbone's own pre-game view of the game (expected shots
#              and margin, conversion, venue term, both teams' attack and
#              defence), recent residual "form" for each team, travel km,
#              time zones, rest difference, the v1 venue-experience ratio,
#              finals flag and stage of the season.
# Every training row is the backbone's *pre-game* state for a past game (the
# pass records it as it goes: SR_LOG_COLS), so the layer never sees a rating
# that already knew that game's result.
#
# Engines (parsnip): "xgboost" (boost_tree) and "glmnet" (linear_reg).
# Hyper-parameters are tuned once with tune::tune_grid() on expanding-window
# season splits inside 2000-2016 (tune_residual_layer()); in the backtest
# the workflow is refitted at the start of every season on all earlier
# seasons from 2000.
#
# The adjustment d moves the backbone's simulated margins: home + d/2,
# away - d/2. prob_home = mean(clamp(M + d + 0.5, 0, 1)) over the backbone's
# integer margins M, which is P(M + d > 0) with each integer margin spread
# uniformly over +-0.5 (at d = 0 it is exactly P(M > 0) + 0.5 P(M = 0)).

suppressPackageStartupMessages({
  library(parsnip); library(recipes); library(workflows)
  library(rsample); library(tune); library(yardstick); library(dials)
})
source(here::here("scripts", "model_v2", "eval", "models", "shots_ratings.R"))

ML_FEATURES <- c("exp_margin", "exp_total", "mh", "ma", "conv", "V",
                 "att_h", "def_h", "att_a", "def_a",
                 "form_att_h", "form_def_h", "form_att_a", "form_def_a",
                 "km", "tz", "rest", "vexp", "is_final", "stage")

ml_frame <- function(d) {
  d <- tibble::as_tibble(d)
  d %>% mutate(
    exp_total = (1 + 5 * conv) * (mh + ma),
    stage = round_key %% 100,
    is_final = as.numeric(is_final),
    resid = if ("margin" %in% names(d)) margin - exp_margin else NA_real_)
}

sr_log_frame <- function(state) {
  if (!length(state$log)) return(NULL)
  ml_frame(as.data.frame(do.call(rbind, state$log)))
}

ml_spec <- function(engine = c("xgboost", "glmnet"), hyper = NULL) {
  engine <- match.arg(engine)
  spec <- if (engine == "xgboost") {
    boost_tree(trees = tune(), tree_depth = tune(), learn_rate = tune(),
               min_n = tune(), sample_size = tune(), mtry = tune()) %>%
      set_engine("xgboost", nthread = 1) %>% set_mode("regression")
  } else {
    linear_reg(penalty = tune(), mixture = tune()) %>% set_engine("glmnet")
  }
  if (!is.null(hyper)) spec <- finalize_model(spec, tibble::as_tibble(hyper))
  spec
}

ml_workflow <- function(engine, hyper = NULL) {
  rec <- recipe(resid ~ ., data = tibble::as_tibble(
    setNames(as.list(rep(0, length(ML_FEATURES) + 1)), c(ML_FEATURES, "resid")))) %>%
    step_zv(all_predictors()) %>%
    step_normalize(all_predictors())
  workflow() %>% add_recipe(rec) %>% add_model(ml_spec(engine, hyper))
}

# Expanding-window season splits: assess on season s, train on
# [train_from, s - 1].
season_splits <- function(d, assess_seasons, train_from = 2000) {
  splits <- lapply(assess_seasons, function(s) {
    make_splits(list(analysis = which(d$season >= train_from & d$season < s),
                     assessment = which(d$season == s)), data = d)
  })
  manual_rset(splits, paste0("assess_", assess_seasons))
}

tune_residual_layer <- function(log_df, engine = "xgboost",
                                assess_seasons = 2009:2016, train_from = 2000,
                                grid_size = 30, seed = 2027) {
  d <- log_df %>% filter(season >= train_from, season <= max(assess_seasons)) %>%
    select(all_of(c(ML_FEATURES, "resid", "season")))
  rs <- season_splits(d, assess_seasons, train_from)
  wf <- ml_workflow(engine)
  wf <- wf %>% update_recipe(recipe(resid ~ ., data = d %>% select(-season)) %>%
                               step_zv(all_predictors()) %>% step_normalize(all_predictors()))
  pset <- extract_parameter_set_dials(wf)
  if (engine == "xgboost") {
    pset <- pset %>% update(mtry = mtry(c(2L, length(ML_FEATURES))),
                            trees = trees(c(50L, 800L)),
                            tree_depth = tree_depth(c(1L, 5L)),
                            learn_rate = learn_rate(c(-3, -1)),
                            sample_size = sample_prop(c(0.5, 1)))
  }
  set.seed(seed)
  grid <- grid_space_filling(pset, size = grid_size)
  res <- tune_grid(wf, resamples = rs, grid = grid,
                   metrics = metric_set(mae, rmse),
                   control = control_grid(save_pred = FALSE))
  best <- select_best(res, metric = "mae")
  # Baseline: predicting a zero residual (= the backbone alone).
  base <- purrr::map_dfr(rs$splits, function(s) {
    a <- assessment(s); tibble(mae = mean(abs(a$resid)), rmse = sqrt(mean(a$resid^2)))
  })
  list(engine = engine, best = best, results = collect_metrics(res),
       backbone = tibble(mae = mean(base$mae), rmse = mean(base$rmse)))
}

fit_residual_layer <- function(train, engine, hyper) {
  d <- train %>% select(all_of(c(ML_FEATURES, "resid")))
  wf <- workflow() %>%
    add_recipe(recipe(resid ~ ., data = d) %>% step_zv(all_predictors()) %>%
                 step_normalize(all_predictors())) %>%
    add_model(ml_spec(engine, hyper))
  fit(wf, d)
}

residual_ml_model <- function(backbone_params, engine = "xgboost", hyper,
                              train_from = 2000, name = NULL, travel = NULL,
                              keep_samples = TRUE) {
  bp <- modifyList(backbone_params, list(record = TRUE))
  bb <- shots_ratings_model(bp, name = "backbone", travel = travel,
                            keep_samples = TRUE)
  fits <- new.env()
  name <- name %||% paste("Shots ratings +", engine, "residual")
  m <- new_model(name, function(history, fixtures, context) {
    out <- bb$predict(history, fixtures, context)
    s <- context$season
    key <- as.character(s)
    if (is.null(fits[[key]])) {
      lg <- sr_log_frame(bb$state()$state)
      train <- lg %>% filter(season >= train_from, season < s, !is.na(resid))
      rm(list = ls(fits), envir = fits)
      fits[[key]] <- fit_residual_layer(train, engine, hyper)
    }
    # Features for the fixtures from the backbone state the predict call used.
    st <- bb$state()
    f <- sr_features(fixtures, bb$travel, function(x) match(x, st$teams))
    mo <- sr_predict_moments(sr_grow(st$state, length(st$teams)), f,
                             seq_len(f$n), bb$params, st$teams)
    nd <- ml_frame(tibble::as_tibble(mo[c("mh", "ma", "conv", "V", "att_h", "def_h",
                                          "att_a", "def_a", "form_att_h", "form_def_h",
                                          "form_att_a", "form_def_a", "km", "tz", "rest",
                                          "vexp", "round_key", "is_final")]) %>%
                     mutate(exp_margin = mo$mean_margin))
    d <- predict(fits[[key]], nd)$.pred
    out$ml_adjust <- d
    out$prob_home <- purrr::map2_dbl(out$score_samples, d, function(sm, dd) {
      M <- sm[, 1] - sm[, 2]
      mean(pmin(pmax(M + dd + 0.5, 0), 1))
    })
    out$pred_margin <- out$pred_margin + d
    out$pred_home_score <- out$pred_home_score + d / 2
    out$pred_away_score <- out$pred_away_score - d / 2
    out$score_samples <- if (keep_samples) {
      purrr::map2(out$score_samples, d, function(sm, dd) cbind(home = sm[, 1] + dd / 2,
                                                               away = sm[, 2] - dd / 2))
    } else NULL
    out
  })
  m$params <- bp
  m
}
