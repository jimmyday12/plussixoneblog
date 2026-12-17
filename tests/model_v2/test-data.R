# Data layer helpers, and the built tables when they exist.

test_that("haversine distance is right for known city pairs", {
  # MCG to Perth Stadium is about 2,720 km
  expect_equal(haversine_km(-37.8200, 144.9834, -31.9512, 115.8890), 2720, tolerance = 0.01)
  expect_equal(haversine_km(-33.9, 151.2, -33.9, 151.2), 0)
})

test_that("UTC offsets follow daylight saving", {
  expect_equal(utc_offset_hours(as.Date("2026-03-20"), "Australia/Melbourne"), 11)
  expect_equal(utc_offset_hours(as.Date("2026-07-01"), "Australia/Melbourne"), 10)
  expect_equal(utc_offset_hours(as.Date("2026-03-20"), "Australia/Adelaide"), 10.5)
  expect_equal(utc_offset_hours(as.Date("2026-03-20"), "Australia/Brisbane"), 10)
  expect_equal(utc_offset_hours(as.Date("2026-07-01"), "Australia/Perth"), 8)
})

test_that("team names map to the AFLM.rds canonical names", {
  expect_equal(canonical_team(c("Western Bulldogs", "Greater Western Sydney",
                                "Brisbane", "Gold Coast SUNS", "Sydney Swans")),
               c("Footscray", "GWS", "Brisbane Lions", "Gold Coast", "Sydney"))
})

test_that("every venue and team base has coordinates and a valid time zone", {
  v <- venue_table()
  expect_false(anyDuplicated(v$venue) > 0)
  expect_true(all(v$tz %in% OlsonNames()))
  expect_false(anyNA(team_base_table()$base_lat))
})

test_that("live venue experience counts the last n games at the same name", {
  sched <- tibble::tibble(game_id = 1:5, home_team = "A", away_team = c("B", "C", "B", "C", "B"),
                          venue = c("X", "X", "Y", "X", "Z"))
  ve <- live_venue_experience(sched, 4:5, n = 3)
  expect_equal(ve$home_venue_exp_v1, c(2L, 1L))   # game 4: X,Y,X; game 5: Y,X,Z
})

matches_path <- here::here("data_files", "model_v2", "matches.parquet")

test_that("built match table is clean", {
  skip_if_not(file.exists(matches_path), "matches.parquet not built")
  m <- read_cache(matches_path)
  expect_false(anyDuplicated(m$game_id) > 0)
  expect_false(anyNA(m$round_number))
  expect_true(all(m$home_points == 6 * m$home_goals + m$home_behinds))
  expect_true(all(m$away_points == 6 * m$away_goals + m$away_behinds))
  expect_true(all(m$venue %in% venue_table()$venue))
  # one grand final per season (two in 2010: drawn GF and replay)
  gf <- m %>% filter(season >= 1990) %>% count(season, wt = is_grand_final)
  expect_true(all(gf$n[gf$season != 2010] == 1))
  # 2026 Wildcard games are finals
  wc <- m %>% filter(season == 2026, round_label == "Wildcard Finals")
  expect_equal(nrow(wc), 2)
  expect_true(all(wc$is_final))
})
