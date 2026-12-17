# scripts/model_v2/eval/models/lineup_ml.R
#
# Phase 2, Layer B version B2: a tidymodels residual layer with lineup
# features on top of a Layer A backbone (the pattern of residual_ml.R).
#
#   target    actual margin - backbone expected margin (points), from the
#             backbone's own pre-game state for each past game
#   features  the backbone's expected margin, and home - away lineup
#             features at the named level (models/lineups.R, typical window
#             lu_n): L, top-5 change, key / ruck / midfield / general splits,
#             plus each side's number of changes and debutants
# Training starts in 2013 (2012 is the player values' burn-in).
# Hyper-parameters: season CV within 2013-2016 (expanding window, assess
# 2014, 2015, 2016); the engine (xgboost or glmnet) with the lower CV MAE is
# used. In the backtest the workflow is refitted at each season start on
# 2013 to the season before; there is no fit for 2013 itself, so 2013 is
# the backbone. A game without named-lineup features gets no adjustment
# (the fallback to Layer A).

source(here::here("scripts", "model_v2", "eval", "models", "residual_ml.R"))

B2_FEATURES <- c("exp_margin", "dL", "dtop5", "dkey", "druck", "dmid", "dgen",
                 "nchg_h", "nchg_a", "ndeb_h", "ndeb_a")
B2_TRAIN_FROM <- 2013
B2_ASSESS <- 2014:2016

# Lineup features (home - away) for games, from the travel table's lu_ columns.
b2_lineup_frame <- function(travel, n) {
  col <- function(nm, side) travel[[paste0("lu_", nm, "_", side)]]
  tibble(game_id = travel$game_id,
         dL = col(paste0("named_", n), "h") - col(paste0("named_", n), "a"),
         dtop5 = col(paste0("top5_", n), "h") - col(paste0("top5_", n), "a"),
         dkey = col(paste0("key_", n), "h") - col(paste0("key_", n), "a"),
         druck = col(paste0("ruck_", n), "h") - col(paste0("ruck_", n), "a"),
         dmid = col(paste0("mid_", n), "h") - col(paste0("mid_", n), "a"),
         dgen = col(paste0("gen_", n), "h") - col(paste0("gen_", n), "a"),
         nchg_h = col("n_changes", "h"), nchg_a = col("n_changes", "a"),
         ndeb_h = col("n_debut", "h"), ndeb_a = col("n_debut", "a"))
}

b2_spec <- function(engine, hyper = NULL, intercept = TRUE) {
  spec <- if (engine == "xgboost") {
    boost_tree(trees = tune(), tree_depth = tune(), learn_rate = tune(),
               min_n = tune(), sample_size = tune(), mtry = tune()) %>%
      set_engine("xgboost", nthread = 1) %>% set_mode("regression")
  } else linear_reg(penalty = tune(), mixture = tune()) %>% set_engine("glmnet", intercept = intercept)
  if (!is.null(hyper)) spec <- finalize_model(spec, tibble::as_tibble(hyper))
  spec
}

b2_workflow <- function(d, engine, hyper = NULL, intercept = TRUE) {
  workflow() %>%
    add_recipe(recipe(resid ~ ., data = d %>% select(all_of(c(B2_FEATURES, "resid")))) %>%
                 step_zv(all_predictors()) %>% step_normalize(all_predictors())) %>%
    add_model(b2_spec(engine, hyper, intercept))
}

# Training rows: the backbone's pass log joined to the lineup features.
b2_training_frame <- function(state, travel, n) {
  sr_log_frame(state) %>% select(game_id, season, exp_margin, resid) %>%
    inner_join(b2_lineup_frame(travel, n), by = "game_id") %>%
    filter(season >= B2_TRAIN_FROM, !is.na(resid), !is.na(dL))
}

tune_b2 <- function(d, engine, grid_size = 30, seed = 2027) {
  d <- d %>% filter(season <= max(B2_ASSESS))
  rs <- manual_rset(lapply(B2_ASSESS, function(s) make_splits(
    list(analysis = which(d$season >= B2_TRAIN_FROM & d$season < s),
         assessment = which(d$season == s)), data = d)), paste0("assess_", B2_ASSESS))
  wf <- b2_workflow(d, engine)
  pset <- extract_parameter_set_dials(wf)
  if (engine == "xgboost")
    pset <- pset %>% update(mtry = mtry(c(1L, length(B2_FEATURES))), trees = trees(c(50L, 800L)),
                            tree_depth = tree_depth(c(1L, 4L)), learn_rate = learn_rate(c(-3, -1)),
                            sample_size = sample_prop(c(0.5, 1)))
  set.seed(seed)
  grid <- grid_space_filling(pset, size = grid_size)
  res <- tune_grid(wf, resamples = rs, grid = grid, metrics = metric_set(mae, rmse),
                   control = control_grid(save_pred = FALSE))
  best <- select_best(res, metric = "mae")
  base <- purrr::map_dfr(rs$splits, function(s) {
    a <- assessment(s); tibble(mae = mean(abs(a$resid)), rmse = sqrt(mean(a$resid^2)))
  })
  list(engine = engine, best = as.list(best %>% select(-.config)),
       cv_mae = collect_metrics(res) %>% filter(.metric == "mae") %>%
         semi_join(best, by = ".config") %>% pull(mean),
       backbone_cv_mae = mean(base$mae))
}

# Harness model: the backbone plus the B2 adjustment d (points) on its
# simulated margins (home + d/2, away - d/2), as residual_ml_model().
b2_model <- function(base_params, engine, hyper, travel, n, name = "B2", intercept = TRUE) {
  bp <- modifyList(base_params, list(record = TRUE, lineup = "none"))
  bb <- shots_ratings_model(bp, name = "backbone", travel = travel, keep_samples = TRUE)
  lf <- b2_lineup_frame(travel, n)
  fits <- new.env()
  m <- new_model(name, function(history, fixtures, context) {
    out <- bb$predict(history, fixtures, context)
    key <- as.character(context$season)
    if (is.null(fits[[key]])) {
      rm(list = ls(fits), envir = fits)
      tr <- tryCatch(b2_training_frame(bb$state()$state, travel, n) %>% filter(season < context$season),
                     error = function(e) NULL)
      fits[[key]] <- if (!is.null(tr) && nrow(tr) >= 100)
        tryCatch(fit(b2_workflow(tr, engine, hyper, intercept), tr %>% select(all_of(c(B2_FEATURES, "resid")))),
                 error = function(e) NULL) else NULL
    }
    nd <- tibble(game_id = out$game_id, exp_margin = out$mean_margin) %>%
      left_join(lf, by = "game_id")
    ok <- stats::complete.cases(nd[, B2_FEATURES])
    d <- numeric(nrow(nd))
    if (!is.null(fits[[key]]) && any(ok))
      d[ok] <- tryCatch(predict(fits[[key]], nd[ok, ])$.pred, error = function(e) rep(0, sum(ok)))
    out$b2_adjust <- d
    out$lineup_source <- ifelse(ok & !is.null(fits[[key]]), "named", "none")
    out$prob_home <- purrr::map2_dbl(out$score_samples, d, function(sm, dd) {
      M <- sm[, 1] - sm[, 2]; mean(pmin(pmax(M + dd + 0.5, 0), 1))
    })
    out$pred_margin <- out$pred_margin + d
    out$mean_margin <- out$mean_margin + d
    out$pred_home_score <- out$pred_home_score + d / 2
    out$pred_away_score <- out$pred_away_score - d / 2
    out$score_samples <- purrr::map2(out$score_samples, d, function(sm, dd)
      cbind(home = sm[, 1] + dd / 2, away = sm[, 2] - dd / 2))
    out
  })
  m$params <- bp
  m
}
