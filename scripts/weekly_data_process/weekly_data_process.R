# Script to run weekly updating of data, ratings simulations and predictions. Data should be saved into github for us by blog.
set.seed(42)

# Preamble ----------------------------------------------------------------
# Load libraries
library(fitzRoy)
library(pacman)
library(tidyverse)
library(elo)
library(here)
library(lubridate)
library(tibbletime)
library(cli)
#library(furrr)
#plan(multisession)

cli_progress_step("Setup")

# Source functions
source(here::here("scripts", "weekly_data_process", "0-functions.R"))
source(here::here("scripts", "weekly_data_process", "0a-check-data.R"))
source(here::here("scripts", "weekly_data_process", "1-get-data.R"))
source(here::here("scripts", "weekly_data_process", "2-elo_prep.R"))
source(here::here("scripts", "weekly_data_process", "2a-covid_fix.R"))
source(here::here("scripts", "weekly_data_process", "3-elo-run.R"))
source(here::here("scripts", "weekly_data_process", "4-sims.R"))
source(here::here("scripts", "weekly_data_process", "5-finals_sims.R"))
source(here::here("scripts", "weekly_data_process", "new_elo_model.R"))

# Set some parameters
filt_date       <- Sys.Date()
fixture_bug     <- FALSE
grand_final_bug <- FALSE
save_data       <- TRUE
# Model: "v1" (Elo, below) or "v2" (scripts/model_v2/, set in data_process.yaml).
# Both write the same files; rollback is setting it back to v1.
MODEL_VERSION   <- Sys.getenv("MODEL_VERSION", "v1")
sim_num         <- 10000
manual_overide  <- TRUE

# Derive season and new_season automatically from fixture/results availability
.current_year <- lubridate::year(Sys.Date())

.next_fixture <- tryCatch(
  suppressWarnings(fitzRoy::fetch_fixture_afl(season = .current_year + 1)),
  error   = function(e) NULL,
  warning = function(w) NULL
)

if (!is.null(.next_fixture) && nrow(.next_fixture) > 0) {
  .afl_year  <- .current_year + 1
  new_season <- TRUE
  cli_progress_step("New AFL season!")
} else {
  .afl_year <- .current_year
  .recent_results <- tryCatch(
    suppressWarnings(fitzRoy::fetch_results_afl(season = .afl_year)),
    error   = function(e) NULL,
    warning = function(w) NULL
  )
  new_season <- is.null(.recent_results) || nrow(.recent_results) == 0
  rm(.recent_results)
}

season <- .afl_year
rm(.next_fixture, .current_year, .afl_year)

# New ELO parameters (tuned 2026)
params <- list(
  v             = 5.980,
  base_k        = 6.730,
  carryOver     = 0.619,
  finals_k_mult = 0.354,
  B             = 0.040
)

# Check Data ----------------------------------------------------------------
if (!new_season) {
  cli_progress_step("Checking for new data")
  
  new_results <- check_results(season)
  new_fixture <- check_fixture(season, new_season)
  
  if (new_results | new_fixture) {
    cli_alert_info("New data found!")
    new_data <- TRUE
  } else {
    cli_alert_info("No new data found!")
    new_data <- FALSE
  }
} else {
  cli_alert_info("New season - running script!")
  new_data <- TRUE
}

# Manual override
if(manual_overide) {
  new_data <- TRUE
}


# Get Data ----------------------------------------------------------------
if (new_data) {
  cli_progress_step("Getting data")
  dat <- get_data(season,
                  filt_date,
                  grand_final_bug = grand_final_bug,
                  fixture_bug = fixture_bug,
                  opening_round = opening_round
  )
  
  # check if it's opening round
  opening_round <- new_season | 
    isTRUE(max(dat$results$Round.Number[dat$results$Season == season], na.rm = TRUE) == 0)
  
   # check if home and away season is done
  home_away_ongoing <- any(dat$fixture$status != "CONCLUDED" & !dat$fixture$Finals)
  finals_started <- any(dat$fixture$status == "CONCLUDED" & dat$fixture$Finals)
  finals_scheduled <- any(dat$fixture$Finals)

  
  # Data Cleaning -----------------------------------------------------------
  cli_progress_step("Cleaning data")
  # Bind together and fix stadiums
  # Fixture is broken, lets see if removing round helps
  #dat$fixture$Round = NA
  dat$fixture <- dat$fixture %>% filter(status != "CONCLUDED")
  dat$game_dat <- bind_rows(dat$results, dat$fixture)
  
  dup_games <- dat$game_dat %>% select(Date, Home.Team, Away.Team) %>% duplicated()
  dat$game_dat <- dat$game_dat[!dup_games,]
  
  dat$game_dat <- dat$game_dat %>%
    mutate(Game = if_else(!is.na(Game), Game,
                          max(Game, na.rm = TRUE) + cumsum(is.na(Game)))) %>%
    ungroup() %>%
    mutate(Venue = stringr::str_trim(Venue) %>% venue_fix()) %>%
    mutate(Round = Round.Number) 
  
  # ELO Prep
  last_n_games <- 100
  dat$game_dat <- elo_prep_calculations(dat$game_dat,
                                        states = dat$states,
                                        last_n_games = last_n_games
  )
  
  dat$game_dat <- dat$game_dat %>%
    mutate(Home.Interstate = ifelse(is.na(Home.Interstate), FALSE, Home.Interstate),
           Away.Interstate = ifelse(is.na(Away.Interstate), FALSE, Away.Interstate))
  
  # Get results
  dat$results <- dat$game_dat %>%
    filter(!is.na(Home.Points))
  
  # Get fixture
  dat$fixture <- dat$game_dat %>%
    filter(is.na(Home.Points))
  
  
  # The season is done once every game in the fixture has been played. Testing
  # the full fixture rather than the filtered one matters between finals weeks,
  # when the next week's games are still listed with placeholder teams and
  # dat$fixture can be empty even though the season has games to go
  season_complete <- nrow(dat$fixture_all) > 0 &&
    all(dat$fixture_all$status == "CONCLUDED")
    
  # COVID Fix
  covid_seas <- isTRUE(last(dat$fixture$Round) < 18)
  
  if (covid_seas & !season_complete) dat$fixture <- fix_covid_season(dat$fixture)
  
  
  # Run ELO calculation -----------------------------------------------------
  cli_progress_step("Doing ELOs")
  elo_dat <- run_new_elo(dat$results, params, use_margin = FALSE)
  dat$results <- elo_dat$results
  margin_cal  <- fit_margin_calibration(elo_dat$results)  

  # Model v2 (docs/model-v2/phase3-sims-and-outputs.md): hand the cleaned data
  # to v2, which writes the same files to processed-data/ and raw-data/.
  # v1's predictions, sims and saving below are skipped.
  if (MODEL_VERSION == "v2") {
    cli_progress_step("Model v2")
    v2_env <- new.env()
    source(here::here("scripts", "model_v2", "run_weekly_v2.R"), local = v2_env)
    if (save_data) v2_env$run_weekly_v2_live(dat$results, dat$fixture, season)
  } else {
  
  # Last completed round. Defined here rather than inside the simulation block
  # below because that block is skipped once the H&A season is done, but finals
  # and the prediction history still need it
  current_round <- if (new_season) 0 else last(dat$results$Round)
  
  # In season stuff --------------------------------------------------------
  if (!season_complete){
  
    # Predictions ------------------------------------------------------------
    
    cli_progress_step("Doing Predictions")
    # Do predictions
    dat$predictions <- dat$fixture %>%
      mutate(
        Day        = format(Date, "%a, %d"),
        Time       = format(Date, "%H:%M"),
        Probability = round(predict_with_ratings(params, dat$fixture, elo_dat$final_ratings), 3),
        Prediction  = round(calibrate_margin(Probability, margin_cal), 1),
        Result      = case_when(
          Probability > 0.5 ~ paste(Home.Team, "by", round(abs(Prediction), 0)),
          Probability < 0.5 ~ paste(Away.Team, "by", round(abs(Prediction), 0)),
          TRUE ~ "Draw"
        )
      ) %>%
      select(Season, Game, Date, Day, Time, Round.Number, Venue,
             Home.Team, Away.Team, Prediction, Probability, Result)    
    cli_progress_done()
    
  }
  

  # Simulation --------------------------------------------------------------
  # Skip if home_away has finished
  if (home_away_ongoing) {
    cli_progress_step("Home and away still ongoing. Doing In Season Simulations")
    sim_dat <- list()
    
    # do sims
    sim_dat <- append(
      sim_dat,
      do_sims(sim_num, dat$results, dat$fixture, elo_dat, params, margin_cal)
    )
    
    # combine
    res <- dat$results %>% filter(Season == season)
    if (nrow(res) == 0) res <- NULL
    sim_dat$sim_data_all <- combine_sim_dat(sim_dat$sim_data, res)
    
    if (new_season) {
      season <- last(dat$results$Season) + 1
    } else {
      season <- last(dat$results$Season)
    }
    
    # summarise
    sim_dat$sim_data_summary <- calculate_sim_perc(
      sim_dat$sim_data_all,
      season,
      current_round, sim_num
    )
    
    # Combine these simulations with previous ones for plotting
    # Load old sims
    past_sims <- read_rds(here::here("data_files", "raw-data", "AFLM_sims.rds"))
    #past_sims$sim_data_summary <- past_sims$sim_data_summary |> mutate(Season == 2024)
    
    combine_past_sims(sim_dat$sim_data_summary, current_round, season, past_sims)
    
    sim_dat$simCount <- count_sims(
      sim_dat$sim_data_all,
      sim_dat$sim_data_summary,
      sim_num,
      season,
      current_round,
      past_sims
    )
    
    simWins <- 
      sim_dat$sim_data_summary %>%
      arrange(Wins)
    #rm(past_sims)

  } else {
    cli_alert_info("Home and away finished")
  }
  
  # Finals Sims -------------------------------------------------------------
  # source finals sims
  if (!season_complete){
    cli_alert_info("Season still going...")
  
  if (home_away_ongoing) {
    cli_progress_step("H&A In Progress. Doing Finals Sims in H&A")
    last_round <- last(dat$fixture$Round.Number)
    
    finals_sims <- do_finals_sims(
      sim_data_all = sim_dat$sim_data_all,
      game_dat = dat$game_dat,
      sim_num = sim_num,
      elo_dat = elo_dat,
      params = params,
      margin_cal = margin_cal,
      sim_elo_perterbed = sim_dat$sim_elo_perterbed,
      last_round = last_round
    )
    
    finals_dat <- combine_finals_sims(
      final_game = finals_sims$final_game,
      sim_data_summary = sim_dat$sim_data_summary,
      results = dat$results,
      elo_dat = elo_dat,
      sim_num = sim_num,
      ladder = dat$ladder
    )
    

    finals_dat$home_away_ongoing <- home_away_ongoing
  }
  
  if (finals_scheduled | finals_started) {
    cli_progress_step("Finals in progress. Doing Finals Sims In Finals")
    final_sim_num <- 1000
    sim_dat <- read_rds(here::here("data_files", "raw-data", "AFLM_sims.rds"))
    
    finals_results <- dat$results %>% 
      filter(Season == season & Round.Type == "Finals")
    
    if(nrow(finals_results) == 0) finals_results <- NULL
    
    finals_weeks_completed <- length(unique(finals_results$Round))
    last_round <- last(dat$fixture$Round.Number)
    
    
    finals_sims <- do_finals_sims(sim_data_all = sim_dat$sim_data_all, 
                                  game_dat = dat$game_dat, 
                                  sim_num = final_sim_num,
                                  elo_dat = elo_dat,
                                  params = params,
                                  margin_cal = margin_cal,
                                  sim_elo_perterbed = NULL,
                                  last_round = last_round,
                                  ladder = dat$ladder,
                                  home_away_ongoing = home_away_ongoing,
                                  finals_started = finals_started,
                                  finals_week = finals_weeks_completed,
                                  finals_results = finals_results)
    
    finals_dat <- combine_finals_sims(
      final_game = finals_sims$final_game,
      sim_data_summary = sim_dat$sim_data_summary,
      results = dat$results,
      elo_dat = elo_dat,
      sim_num = final_sim_num,
      ladder = dat$ladder,
      home_and_away_complete = TRUE
    )
    
    finals_dat$home_away_ongoing <- home_away_ongoing
    
  }
  
  } else {
    cli_alert_info("Season completed!")
  }
  # Save Data ---------------------------------------------------------------
  
  if(save_data) {
    
    cli_progress_step("Saving data")
    
    # Create list
    aflm_data <- list(
      results     = dat$results,
      elo         = elo_to_long(elo_dat$results),
      predictions = dat$predictions
    )
    
    # Save core data
    write_rds(aflm_data, file = here::here("data_files", "raw-data", "AFLM.rds"), compress = "bz")
    write_csv(aflm_data$results, file = here::here("data_files", "processed-data", "AFLM_results.csv"))
    
    # Save predictions
    if (!season_complete) {
      predictions_csv <- aflm_data$predictions %>%
        select(Season, round = Round.Number, Date, Home.Team, Away.Team, Probability, Prediction)
      write_csv(aflm_data$predictions, file = here::here("data_files", "raw-data", "predictions.csv"))
      write_csv(predictions_csv,       file = here::here("data_files", "raw-data", "predictions_new.csv"))
      write_csv(aflm_data$predictions, file = here::here("data_files", "processed-data", "AFLM_predictions.csv"))
    }
    
    # Save predictions history. Nothing to record if there are no predictions -
    # between finals weeks the fixture can be empty while we wait on the AFL to
    # name the next week's games
    if (!season_complete && nrow(dat$predictions) > 0) {
      pred_history_path <- here::here("data_files", "processed-data",
                                      paste0("AFLM_predictions_history_",
                                             max(dat$predictions$Season), ".csv"))
      
      # Capture all current-season results not in predictions (fixture),
      # including mid-round games completed between runs and Opening Round
      current_round_results <- dat$results %>%
        filter(Season == max(dat$predictions$Season)) %>%
        anti_join(dat$predictions,
                  by = c("Season", "Round.Number", "Home.Team", "Away.Team")) %>%
        mutate(Predicted_Round = current_round,
               Predicted_At    = as.character(format(Sys.time(), "%Y-%m-%d %H:%M")),
               Time            = NA_character_) %>%
        select(any_of(names(dat$predictions)), Predicted_Round, Predicted_At, Time)
      
      new_preds <- dat$predictions %>%
        mutate(Predicted_Round = current_round,
               Predicted_At    = as.character(format(Sys.time(), "%Y-%m-%d %H:%M")),
               Time            = as.character(Time)) %>%
        bind_rows(current_round_results)
      
      if (file.exists(pred_history_path)) {
        existing <- read_csv(pred_history_path, show_col_types = FALSE)
        
        if (nrow(existing) == 0) {
          write_csv(new_preds, pred_history_path)
        } else {
          existing <- existing %>%
            mutate(Time         = as.character(Time),
                   Predicted_At = as.character(Predicted_At)) %>%
            filter(Predicted_Round != unique(new_preds$Predicted_Round)) %>%
            select(-Game) %>%
            left_join(
              dat$game_dat %>% select(Game, Season, Round.Number, Home.Team, Away.Team),
              by = c("Season", "Round.Number", "Home.Team", "Away.Team")
            )
          combined <- bind_rows(existing, new_preds)
          latest_dates <- combined %>%
            group_by(Game) %>%
            slice_max(Predicted_Round, n = 1, with_ties = FALSE) %>%
            ungroup() %>%
            select(Game, Date_latest = Date, Day_latest = Day)
          combined <- combined %>%
            left_join(latest_dates, by = "Game") %>%
            mutate(Date = Date_latest, Day = Day_latest) %>%
            select(-Date_latest, -Day_latest)
          write_csv(combined, pred_history_path)
        }
      } else {
        write_csv(new_preds, pred_history_path)
      }
    }
    
    # Save ELO
    write_csv(aflm_data$elo, file = here::here("data_files", "raw-data", "AFLM_elo.csv"))
    write_csv(aflm_data$elo, file = here::here("data_files", "processed-data", "AFLM_elo.csv"))
    
    elo <- aflm_data$elo
    
    current_elo <- elo %>%
      group_by(Team) %>%
      filter(Game == max(Game)) %>%
      filter(Game > 16000) %>%
      arrange(desc(ELO)) %>%
      mutate(ELO_change = ELO - ELO_pre,
             Season     = format(Date, "%Y")) %>%
      select(Team, Date, Game, Season, Round, ELO, ELO_pre, ELO_change) %>%
      mutate(Updated = Sys.time())
    
    write_csv(current_elo, file = here::here("data_files", "raw-data", "current_elo.csv"))
    
    # Save sims
    if (!season_complete) {
      if (home_away_ongoing | finals_scheduled | finals_started) {
        
        aflm_sims <- list(
          sim_data_summary = sim_dat$sim_data_summary,
          sim_data_all     = sim_dat$sim_data_all,
          simCount         = sim_dat$simCount
        )
        
        write_rds(aflm_sims,
                  file     = here::here("data_files", "raw-data", "AFLM_sims.rds"),
                  compress = "bz")
        
        write_csv(aflm_sims$sim_data_summary,
                  file = here::here("data_files", "raw-data", "AFLM_sims_summary.csv"))
        write_csv(aflm_sims$simCount,
                  file = here::here("data_files", "raw-data", "AFLM_sims_positions.csv"))
        
        write_csv(finals_dat$sims_combined,
                  file = here::here("data_files", "processed-data", "AFLM_sims_combined.csv"))
        
        # Sims history
        existing_path <- here::here("data_files", "processed-data", "AFLM_sims_history.csv")
        
        new_sims <- finals_dat$sims_combined %>%
          mutate(Updated = Sys.time())
        
        if (file.exists(existing_path)) {
          existing <- read_csv(existing_path, show_col_types = FALSE,
                               col_types = cols(
                                 Season = col_double(),
                                 Round  = col_double(),
                                 Margin = col_double(),
                                 .default = col_guess()
                               ))
          
          if (nrow(existing) == 0) {
            write_csv(new_sims, existing_path)
          } else {
            existing <- existing %>%
              mutate(Season = as.numeric(Season),
                     Round  = as.numeric(Round),
                     Margin = as.numeric(Margin)) %>%
              filter(!(Season == unique(new_sims$Season) & Round == unique(new_sims$Round)))
            bind_rows(existing, new_sims) %>% write_csv(existing_path)
          }
        } else {
          write_csv(new_sims, existing_path)
        }
        
        write_csv(data.frame(home_away_ongoing = finals_dat$home_away_ongoing),
                  file = here::here("data_files", "processed-data", "AFLM_home_away_ongoing.csv"))
        
        write_rds(finals_dat,
                  file     = here::here("data_files", "raw-data", "AFLM_finals_sims.rds"),
                  compress = "bz")
      }
    }
    
    cli_progress_done()
  }
  } # end of MODEL_VERSION v1
}

#plan(sequential)

cli_alert_success(paste0("Finished! (model ", MODEL_VERSION, ")"))