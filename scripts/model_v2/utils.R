# scripts/model_v2/utils.R
#
# Shared helpers for model v2: paths, parquet caching, team-name mapping.
# Nothing here is sourced by the live pipeline (scripts/weekly_data_process/).

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(readr)
  library(purrr)
  library(stringr)
  library(here)
})

`%||%` <- function(a, b) if (!is.null(a)) a else b

# ── Paths ─────────────────────────────────────────────────────────────────────

v2_data_dir <- function(...) here::here("data_files", "model_v2", ...)
v2_raw_dir  <- function(...) here::here("data_files", "model_v2", "raw", ...)
v2_src      <- function(...) here::here("scripts", "model_v2", ...)

# ── Cache helpers (parquet via arrow) ─────────────────────────────────────────

write_cache <- function(df, path) {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  arrow::write_parquet(df, path, compression = "zstd")
  invisible(path)
}

read_cache <- function(path) {
  tibble::as_tibble(arrow::read_parquet(path))
}

# Return the cached file if it exists (and refresh = FALSE), otherwise run
# `fetch()` and cache the result. A NULL or zero-row fetch is not cached.
cached <- function(path, fetch, refresh = FALSE) {
  if (!refresh && file.exists(path)) return(read_cache(path))
  df <- fetch()
  if (is.null(df) || nrow(df) == 0) return(df)
  write_cache(df, path)
  df
}

# ── Team names ────────────────────────────────────────────────────────────────
# Canonical names are the ones in data_files/raw-data/AFLM.rds (AFL Tables
# style): "Footscray", "Brisbane Lions", "GWS", "Gold Coast", ...

canonical_team <- function(x) {
  x <- str_trim(as.character(x))
  dplyr::case_when(
    x %in% c("Western Bulldogs", "W Bulldogs", "Bulldogs") ~ "Footscray",
    x %in% c("Brisbane", "Brisbane Lions") ~ "Brisbane Lions",
    x %in% c("GWS", "GWS Giants", "GWS GIANTS", "Greater Western Sydney",
             "Giants") ~ "GWS",
    x %in% c("Gold Coast", "Gold Coast Suns", "Gold Coast SUNS") ~ "Gold Coast",
    x %in% c("Adelaide Crows", "Adelaide", "Kuwarna") ~ "Adelaide",
    x %in% c("West Coast Eagles", "West Coast", "Waalitj Marawar") ~ "West Coast",
    x %in% c("Sydney Swans", "Sydney", "South Melbourne") ~ "Sydney",
    x %in% c("Geelong Cats", "Geelong") ~ "Geelong",
    x %in% c("North Melb", "North Melbourne", "Kangaroos") ~ "North Melbourne",
    x %in% c("Port Adel", "Port Adelaide", "Yartapuulti") ~ "Port Adelaide",
    x %in% c("Narrm") ~ "Melbourne",
    x %in% c("Walyalup") ~ "Fremantle",
    x %in% c("Euro-Yroke") ~ "St Kilda",
    TRUE ~ x
  )
}

# Key used to join the same game across sources: season + date + home + away.
game_key <- function(season, date, home, away) {
  paste(season, as.character(as.Date(date)), canonical_team(home),
        canonical_team(away), sep = "|")
}
