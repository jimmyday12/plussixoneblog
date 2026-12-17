# scripts/model_v2/data/venues.R
#
# Venue table (lat/long, state, IANA time zone) and team home-base table.
#
# Starting point: data_files/raw-data/states.rds, which has a State for 49
# venues and 20 teams but no coordinates. Differences from states.rds:
#   - adds lat/long and time zone for every venue in AFLM.rds (52 venues);
#   - adds 4 venues states.rds doesn't have: Norwood Oval, Barossa Park,
#     Hands Oval, Summit Sports Park;
#   - fixes the Gabba, whose Ground is "Moorabbin Oval" in states.rds;
#   - team bases change over time (South Melbourne -> Sydney 1982, Brisbane
#     Bears at Carrara until 1992), so the team table has season ranges.
#
# Coordinates are to roughly 1 km, which is plenty for travel distance.
# Outputs: data_files/model_v2/venues.csv, data_files/model_v2/team_bases.csv

source(here::here("scripts", "model_v2", "utils.R"))

venue_table <- function() {
  tibble::tribble(
    ~venue,                ~ground,                         ~city,          ~state, ~lat,      ~lon,     ~tz,
    "M.C.G.",              "Melbourne Cricket Ground",      "Melbourne",    "VIC", -37.8200, 144.9834, "Australia/Melbourne",
    "Docklands",           "Docklands Stadium",             "Melbourne",    "VIC", -37.8165, 144.9475, "Australia/Melbourne",
    "Kardinia Park",       "Kardinia Park",                 "Geelong",      "VIC", -38.1580, 144.3546, "Australia/Melbourne",
    "Princes Park",        "Princes Park",                  "Melbourne",    "VIC", -37.7840, 144.9620, "Australia/Melbourne",
    "Waverley Park",       "Waverley Park",                 "Melbourne",    "VIC", -37.9260, 145.1880, "Australia/Melbourne",
    "Victoria Park",       "Victoria Park",                 "Melbourne",    "VIC", -37.7980, 144.9840, "Australia/Melbourne",
    "Western Oval",        "Western Oval",                  "Melbourne",    "VIC", -37.7990, 144.8880, "Australia/Melbourne",
    "Moorabbin Oval",      "Moorabbin Oval",                "Melbourne",    "VIC", -37.9380, 145.0420, "Australia/Melbourne",
    "Windy Hill",          "Windy Hill",                    "Melbourne",    "VIC", -37.7520, 144.9200, "Australia/Melbourne",
    "Arden St",            "Arden Street Oval",             "Melbourne",    "VIC", -37.7990, 144.9410, "Australia/Melbourne",
    "Junction Oval",       "Junction Oval",                 "Melbourne",    "VIC", -37.8560, 144.9780, "Australia/Melbourne",
    "Lake Oval",           "Lake Oval",                     "Melbourne",    "VIC", -37.8400, 144.9590, "Australia/Melbourne",
    "Glenferrie Oval",     "Glenferrie Oval",               "Melbourne",    "VIC", -37.8210, 145.0350, "Australia/Melbourne",
    "Brunswick St",        "Brunswick Street Oval",         "Melbourne",    "VIC", -37.7880, 144.9800, "Australia/Melbourne",
    "Coburg Oval",         "Coburg City Oval",              "Melbourne",    "VIC", -37.7430, 144.9650, "Australia/Melbourne",
    "Punt Rd",             "Punt Road Oval",                "Melbourne",    "VIC", -37.8230, 144.9880, "Australia/Melbourne",
    "Toorak Park",         "Toorak Park",                   "Melbourne",    "VIC", -37.8550, 145.0140, "Australia/Melbourne",
    "Yarraville Oval",     "Yarraville Oval",               "Melbourne",    "VIC", -37.8160, 144.8890, "Australia/Melbourne",
    "Corio Oval",          "Corio Oval",                    "Geelong",      "VIC", -38.1430, 144.3620, "Australia/Melbourne",
    "Olympic Park",        "Olympic Park",                  "Melbourne",    "VIC", -37.8240, 144.9840, "Australia/Melbourne",
    "East Melbourne",      "East Melbourne Cricket Ground", "Melbourne",    "VIC", -37.8150, 144.9850, "Australia/Melbourne",
    "Eureka Stadium",      "Eureka Stadium",                "Ballarat",     "VIC", -37.5390, 143.8480, "Australia/Melbourne",
    "Euroa",               "Euroa Oval",                    "Euroa",        "VIC", -36.7550, 145.5700, "Australia/Melbourne",
    "Yallourn",            "Yallourn Oval",                 "Yallourn",     "VIC", -38.1800, 146.3600, "Australia/Melbourne",
    "S.C.G.",              "Sydney Cricket Ground",         "Sydney",       "NSW", -33.8917, 151.2247, "Australia/Sydney",
    "Sydney Showground",   "Sydney Showground Stadium",     "Sydney",       "NSW", -33.8434, 151.0674, "Australia/Sydney",
    "Stadium Australia",   "Stadium Australia",             "Sydney",       "NSW", -33.8470, 151.0634, "Australia/Sydney",
    "Blacktown",           "Blacktown International Sportspark", "Sydney",  "NSW", -33.7680, 150.8590, "Australia/Sydney",
    "Albury",              "Albury Oval",                   "Albury",       "NSW", -36.0800, 146.9150, "Australia/Sydney",
    "Manuka Oval",         "Manuka Oval",                   "Canberra",     "ACT", -35.3181, 149.1347, "Australia/Sydney",
    "Bruce Stadium",       "Bruce Stadium",                 "Canberra",     "ACT", -35.2500, 149.1020, "Australia/Sydney",
    "Gabba",               "The Gabba",                     "Brisbane",     "QLD", -27.4858, 153.0381, "Australia/Brisbane",
    "Brisbane Exhibition", "Brisbane Exhibition Ground",    "Brisbane",     "QLD", -27.4520, 153.0330, "Australia/Brisbane",
    "Carrara",             "Carrara Stadium",               "Gold Coast",   "QLD", -28.0063, 153.3664, "Australia/Brisbane",
    "Cazaly's Stadium",    "Cazaly's Stadium",              "Cairns",       "QLD", -16.9360, 145.7490, "Australia/Brisbane",
    "Riverway Stadium",    "Riverway Stadium",              "Townsville",   "QLD", -19.3170, 146.7330, "Australia/Brisbane",
    "Adelaide Oval",       "Adelaide Oval",                 "Adelaide",     "SA",  -34.9156, 138.5961, "Australia/Adelaide",
    "Football Park",       "Football Park",                 "Adelaide",     "SA",  -34.8800, 138.4950, "Australia/Adelaide",
    "Norwood Oval",        "Norwood Oval",                  "Adelaide",     "SA",  -34.9205, 138.6310, "Australia/Adelaide",
    "Barossa Park",        "Barossa Park",                  "Lyndoch",      "SA",  -34.6010, 138.8890, "Australia/Adelaide",
    "Summit Sports Park",  "Summit Sports and Recreation Park", "Mount Barker", "SA", -35.0700, 138.8700, "Australia/Adelaide",
    "Perth Stadium",       "Perth Stadium",                 "Perth",        "WA",  -31.9512, 115.8890, "Australia/Perth",
    "Subiaco",             "Subiaco Oval",                  "Perth",        "WA",  -31.9445, 115.8303, "Australia/Perth",
    "W.A.C.A.",            "WACA Ground",                   "Perth",        "WA",  -31.9600, 115.8800, "Australia/Perth",
    "Hands Oval",          "Hands Memorial Oval",           "Bunbury",      "WA",  -33.3330, 115.6400, "Australia/Perth",
    "York Park",           "York Park",                     "Launceston",   "TAS", -41.4258, 147.1389, "Australia/Hobart",
    "Bellerive Oval",      "Bellerive Oval",                "Hobart",       "TAS", -42.8770, 147.3737, "Australia/Hobart",
    "North Hobart",        "North Hobart Oval",             "Hobart",       "TAS", -42.8730, 147.3150, "Australia/Hobart",
    "Marrara Oval",        "Marrara Oval",                  "Darwin",       "NT",  -12.3990, 130.8870, "Australia/Darwin",
    "Traeger Park",        "Traeger Park",                  "Alice Springs","NT",  -23.7100, 133.8740, "Australia/Darwin",
    "Jiangwan Stadium",    "Jiangwan Stadium",              "Shanghai",     "CHN",  31.3080, 121.5150, "Asia/Shanghai",
    "Wellington",          "Wellington Regional Stadium",   "Wellington",   "NZ",  -41.2730, 174.7860, "Pacific/Auckland"
  )
}

# Home base per team, by season range. `base_venue` gives the coordinates
# and time zone. Victorian clubs are all within ~20 km of each other, so
# they share Melbourne's coordinates apart from Geelong.
team_base_table <- function() {
  tibble::tribble(
    ~team,             ~from, ~to,  ~base_venue,         ~state,
    "Adelaide",         1991, 9999, "Adelaide Oval",     "SA",
    "Port Adelaide",    1997, 9999, "Adelaide Oval",     "SA",
    "Brisbane Lions",   1987, 1992, "Carrara",           "QLD",  # Brisbane Bears
    "Brisbane Lions",   1993, 9999, "Gabba",             "QLD",
    "Gold Coast",       2011, 9999, "Carrara",           "QLD",
    "Sydney",           1897, 1981, "Lake Oval",         "VIC",  # South Melbourne
    "Sydney",           1982, 9999, "S.C.G.",            "NSW",
    "GWS",              2012, 9999, "Sydney Showground", "NSW",
    "West Coast",       1987, 9999, "Perth Stadium",     "WA",
    "Fremantle",        1995, 9999, "Perth Stadium",     "WA",
    "Geelong",          1897, 9999, "Kardinia Park",     "VIC",
    "Carlton",          1897, 9999, "M.C.G.",            "VIC",
    "Collingwood",      1897, 9999, "M.C.G.",            "VIC",
    "Essendon",         1897, 9999, "M.C.G.",            "VIC",
    "Fitzroy",          1897, 1996, "M.C.G.",            "VIC",
    "Footscray",        1925, 9999, "M.C.G.",            "VIC",
    "Hawthorn",         1925, 9999, "M.C.G.",            "VIC",
    "Melbourne",        1897, 9999, "M.C.G.",            "VIC",
    "North Melbourne",  1925, 9999, "M.C.G.",            "VIC",
    "Richmond",         1908, 9999, "M.C.G.",            "VIC",
    "St Kilda",         1897, 9999, "M.C.G.",            "VIC",
    "University",       1908, 1914, "M.C.G.",            "VIC"
  ) %>%
    left_join(venue_table() %>% select(base_venue = venue, base_lat = lat,
                                       base_lon = lon, base_tz = tz),
              by = "base_venue")
}

# Great-circle distance in km (haversine).
haversine_km <- function(lat1, lon1, lat2, lon2) {
  rad <- pi / 180
  dlat <- (lat2 - lat1) * rad
  dlon <- (lon2 - lon1) * rad
  a <- sin(dlat / 2)^2 + cos(lat1 * rad) * cos(lat2 * rad) * sin(dlon / 2)^2
  2 * 6371 * asin(pmin(1, sqrt(a)))
}

# UTC offset in hours of time zone `tz` on `date` (DST-aware; 10.5 for Adelaide).
utc_offset_hours <- function(date, tz) {
  out <- rep(NA_real_, length(date))
  ok  <- !is.na(date) & !is.na(tz)
  key <- paste(as.character(date), tz)
  for (k in unique(key[ok])) {
    i  <- which(key == k)
    z  <- format(as.POSIXct(paste(as.character(date[i[1]]), "14:00:00"),
                            tz = tz[i[1]]), "%z")
    sg <- ifelse(substr(z, 1, 1) == "-", -1, 1)
    out[i] <- sg * (as.numeric(substr(z, 2, 3)) + as.numeric(substr(z, 4, 5)) / 60)
  }
  out
}

# Check states.rds against our table: report any venue whose state differs.
compare_with_states_rds <- function() {
  st <- readr::read_rds(here::here("data_files", "raw-data", "states.rds"))
  state_names <- c("Victoria" = "VIC", "New South Wales" = "NSW",
                   "Queensland" = "QLD", "South Australia" = "SA",
                   "Western Australia" = "WA", "Tasmania" = "TAS",
                   "Australian Capital Territory" = "ACT",
                   "Northern Territory" = "NT", "China" = "CHN",
                   "New Zealand" = "NZ")
  st$venue %>%
    transmute(venue = Venue, state_rds = unname(state_names[State])) %>%
    full_join(venue_table() %>% select(venue, state), by = "venue") %>%
    filter(is.na(state_rds) | is.na(state) | state_rds != state)
}

build_venue_tables <- function(write = TRUE) {
  venues <- venue_table()
  bases  <- team_base_table()
  stopifnot(!anyDuplicated(venues$venue), !anyNA(bases$base_lat))
  if (write) {
    dir.create(v2_data_dir(), showWarnings = FALSE, recursive = TRUE)
    write_csv(venues, v2_data_dir("venues.csv"))
    write_csv(bases,  v2_data_dir("team_bases.csv"))
  }
  list(venues = venues, team_bases = bases)
}

if (sys.nframe() == 0) {
  build_venue_tables()
  print(compare_with_states_rds())
}
