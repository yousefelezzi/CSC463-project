-- =============================================================================
-- CSC463 Water use and scarcity: Phase 2, relational schema (PostgreSQL 15+)
-- Guiding question: Which sectors and regions are most at risk of water stress?
--
-- Run from the repository root:
--     psql -d water -v ON_ERROR_STOP=1 -f sql/schema.sql
--
-- The script is idempotent: it drops and recreates the "water" schema.
-- Design notes (3NF):
--   * Every non-key column depends on the whole key and nothing else.
--   * Names repeated in the clean CSVs (country name, region, income level,
--     unit, activity name, source file) are moved to their own tables and
--     referenced by key, so each fact is stored once.
--   * The wide country-year panel (data/clean/country_year.csv) is NOT stored;
--     it is derivable from wb_observation and is exposed as a view instead.
--   * Nested UN attributes/footnotes live in MongoDB. Only the scalar codes
--     needed for filtering (nature, observation status) are kept here.
-- =============================================================================

SET client_min_messages = warning;
DROP SCHEMA IF EXISTS water CASCADE;
RESET client_min_messages;
CREATE SCHEMA water;
SET search_path TO water;

-- ---------------------------------------------------------------------------
-- Dimension / lookup tables
-- ---------------------------------------------------------------------------

-- World Bank geographic region (current snapshot classification).
CREATE TABLE region (
    region_id    SMALLINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    region_name  VARCHAR(80) NOT NULL UNIQUE
);

-- World Bank income group, with an explicit order (1 = lowest income).
CREATE TABLE income_level (
    income_id    SMALLINT PRIMARY KEY CHECK (income_id BETWEEN 1 AND 4),
    income_name  VARCHAR(40) NOT NULL UNIQUE
);

-- One row per country/economy/territory. country_code is the World Bank
-- 3-character economy code and is the shared key with MongoDB.
CREATE TABLE country (
    country_code     CHAR(3)      PRIMARY KEY CHECK (country_code ~ '^[A-Z0-9]{3}$'),
    iso2_code        CHAR(2)      UNIQUE CHECK (iso2_code ~ '^[A-Z0-9]{2}$'),
    country_name     VARCHAR(100) NOT NULL UNIQUE,
    region_id        SMALLINT     REFERENCES region (region_id),
    income_id        SMALLINT     REFERENCES income_level (income_id),
    capital_city     VARCHAR(80),
    longitude        NUMERIC(9,4) CHECK (longitude BETWEEN -180 AND 180),
    latitude         NUMERIC(8,4) CHECK (latitude  BETWEEN  -90 AND  90),
    metadata_source  VARCHAR(60)  NOT NULL,
    -- coordinates are either both known or both unknown
    CONSTRAINT country_coords_pair CHECK ((longitude IS NULL) = (latitude IS NULL))
);

-- UN SDG geographic areas and how each maps to a country (the crosswalk).
-- Aggregates (World, continents, ...) have no country.
CREATE TABLE un_area (
    un_area_code    INTEGER      PRIMARY KEY CHECK (un_area_code > 0),
    un_area_name    VARCHAR(100) NOT NULL,
    area_type       VARCHAR(25)  NOT NULL
                    CHECK (area_type IN ('country_or_territory', 'aggregate')),
    country_code    CHAR(3)      UNIQUE REFERENCES country (country_code),
    mapping_method  VARCHAR(30)  NOT NULL,
    CONSTRAINT un_area_aggregate_has_no_country
        CHECK ((area_type = 'aggregate') = (country_code IS NULL))
);

-- Analysis sectors shared by both sources. Project-defined dimension used to
-- line up UN activities and World Bank withdrawal-share indicators.
CREATE TABLE sector (
    sector_id    SMALLINT    PRIMARY KEY,
    sector_name  VARCHAR(40) NOT NULL UNIQUE,
    is_total     BOOLEAN     NOT NULL DEFAULT FALSE
);

-- UN SDG 6.4.2 "Activity" code list (one activity per sector).
CREATE TABLE activity (
    activity_code  VARCHAR(30)  PRIMARY KEY,
    activity_name  VARCHAR(80)  NOT NULL,
    sdmx_code      VARCHAR(30)  NOT NULL UNIQUE,
    sector_id      SMALLINT     NOT NULL UNIQUE REFERENCES sector (sector_id)
);

-- UN SDG code lists for the remaining dimensions/attributes.
CREATE TABLE reporting_type (
    reporting_type  CHAR(1)     PRIMARY KEY,
    description     VARCHAR(60) NOT NULL
);

CREATE TABLE nature (
    nature_code  VARCHAR(2)  PRIMARY KEY,
    description  VARCHAR(60) NOT NULL
);

CREATE TABLE observation_status (
    status_code  CHAR(1)     PRIMARY KEY,
    description  VARCHAR(60) NOT NULL
);

-- World Bank WDI indicators. Unit and source file depend only on the
-- indicator, so they are stored here rather than on every observation.
CREATE TABLE indicator (
    indicator_code       VARCHAR(20) PRIMARY KEY,
    indicator_name       TEXT        NOT NULL,
    panel_column         VARCHAR(40) NOT NULL UNIQUE,
    unit                 VARCHAR(20) NOT NULL,
    sector_id            SMALLINT    REFERENCES sector (sector_id),
    source_organization  TEXT,
    source_file          TEXT        NOT NULL UNIQUE
);

-- ---------------------------------------------------------------------------
-- Fact tables
-- ---------------------------------------------------------------------------

-- FAO SDG 6.4.2 water-stress severity classes. A value belongs to a level when
-- lower_pct < value <= upper_pct (level 1 also includes 0; level 5 has no upper
-- bound). Stored as data so SQL and Power BI use identical thresholds.
CREATE TABLE stress_level (
    level_id    SMALLINT     PRIMARY KEY CHECK (level_id BETWEEN 1 AND 5),
    level_name  VARCHAR(20)  NOT NULL UNIQUE,
    lower_pct   NUMERIC      NOT NULL UNIQUE CHECK (lower_pct >= 0),
    upper_pct   NUMERIC      UNIQUE,
    CONSTRAINT stress_level_range CHECK (upper_pct IS NULL OR upper_pct > lower_pct)
);

-- World Bank WDI long observations (country x indicator x year).
-- Missing cells are kept (value NULL, status 'missing') so coverage gaps can be
-- queried; invalid values keep their raw text but have a NULL analytic value.
CREATE TABLE wb_observation (
    country_code    CHAR(3)     NOT NULL REFERENCES country (country_code),
    indicator_code  VARCHAR(20) NOT NULL REFERENCES indicator (indicator_code),
    year            SMALLINT    NOT NULL CHECK (year BETWEEN 1960 AND 2100),
    raw_value       TEXT,
    value           NUMERIC     CHECK (value >= 0),
    value_status    VARCHAR(8)  NOT NULL
                    CHECK (value_status IN ('observed', 'missing', 'invalid')),
    is_outlier_iqr  BOOLEAN     NOT NULL DEFAULT FALSE,
    PRIMARY KEY (country_code, indicator_code, year),
    CONSTRAINT wb_value_matches_status
        CHECK ((value_status = 'observed') = (value IS NOT NULL)),
    CONSTRAINT wb_missing_has_no_raw
        CHECK (value_status <> 'missing' OR raw_value IS NULL),
    -- sector withdrawal shares are percentages of total withdrawal
    CONSTRAINT wb_share_is_percentage
        CHECK (indicator_code NOT IN ('ER.H2O.FWAG.ZS', 'ER.H2O.FWDM.ZS', 'ER.H2O.FWIN.ZS')
               OR value IS NULL OR value <= 100)
);

-- UN SDG 6.4.2 water stress by country, year and activity (sector).
-- value is withdrawal / available renewable freshwater, in percent; values
-- above 100 are real (withdrawal exceeds renewable supply) and are retained.
CREATE TABLE un_stress_observation (
    country_code    CHAR(3)     NOT NULL REFERENCES country (country_code),
    year            SMALLINT    NOT NULL CHECK (year BETWEEN 2000 AND 2100),
    activity_code   VARCHAR(30) NOT NULL REFERENCES activity (activity_code),
    reporting_type  CHAR(1)     NOT NULL REFERENCES reporting_type (reporting_type),
    raw_value       TEXT        NOT NULL,
    value           NUMERIC     CHECK (value >= 0),
    value_status    VARCHAR(8)  NOT NULL CHECK (value_status IN ('observed', 'invalid')),
    is_outlier_iqr  BOOLEAN     NOT NULL DEFAULT FALSE,
    nature_code     VARCHAR(2)  NOT NULL REFERENCES nature (nature_code),
    status_code     CHAR(1)     NOT NULL REFERENCES observation_status (status_code),
    data_source     VARCHAR(80),
    PRIMARY KEY (country_code, year, activity_code, reporting_type),
    CONSTRAINT un_value_matches_status
        CHECK ((value_status = 'observed') = (value IS NOT NULL))
);

-- ---------------------------------------------------------------------------
-- Indexes for the common access paths (PK indexes already cover
-- country-first lookups).
-- ---------------------------------------------------------------------------
CREATE INDEX idx_country_region         ON country (region_id);
CREATE INDEX idx_wb_obs_indicator_year  ON wb_observation (indicator_code, year);
CREATE INDEX idx_un_obs_activity_year   ON un_stress_observation (activity_code, year);
