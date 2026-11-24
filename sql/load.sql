-- =============================================================================
-- CSC463 Water use and scarcity: Phase 2, load cleaned data into PostgreSQL
--
-- Run from the repository root AFTER sql/schema.sql (paths are relative):
--     psql -d water -v ON_ERROR_STOP=1 -f sql/load.sql
--
-- Inputs (all produced by cleaning/clean.py, never edited by hand):
--     data/clean/countries.csv            -> region, income_level, country
--     data/clean/country_crosswalk.csv    -> un_area
--     data/clean/world_bank_observations.csv -> wb_observation
--     data/clean/un_water_stress.csv      -> un_stress_observation
--     data/raw/sdg_642_codelists.json     -> activity, reporting_type, nature,
--                                            observation_status (UN code lists)
--     data/raw/datasets/*/Metadata_Indicator_*.csv -> indicator names
-- Not loaded on purpose:
--     country_year.csv   (derivable; exposed as view vw_powerbi_country_year)
--     un_aggregates.csv  (UN group totals; audit export, not country facts)
--     un_water_stress.json (nested copy for MongoDB, Phase 3)
--
-- Uses client-side \copy, so it works without superuser rights. Everything
-- runs in one transaction: any failed check rolls the whole load back.
-- =============================================================================

\set ON_ERROR_STOP on
SET search_path TO water;

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Staging tables: every column as text, exactly as in the CSV headers.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE stg_countries (
    country_code TEXT, country_name TEXT, iso2_code TEXT, region TEXT,
    income_level TEXT, capital_city TEXT, longitude TEXT, latitude TEXT,
    metadata_source TEXT
) ON COMMIT DROP;

CREATE TEMP TABLE stg_crosswalk (
    un_area_code TEXT, un_area_name TEXT, country_code TEXT, area_type TEXT,
    country_name TEXT, mapping_method TEXT
) ON COMMIT DROP;

CREATE TEMP TABLE stg_wb (
    source_country_name TEXT, country_code TEXT, indicator_code TEXT, year TEXT,
    raw_value TEXT, value TEXT, value_status TEXT, unit TEXT, country_name TEXT,
    source_file TEXT, source TEXT, outlier_iqr TEXT
) ON COMMIT DROP;

CREATE TEMP TABLE stg_un (
    country_code TEXT, un_area_code TEXT, country_name TEXT,
    source_country_name TEXT, year TEXT, activity_code TEXT, activity_name TEXT,
    reporting_type TEXT, raw_value TEXT, unit TEXT, source TEXT,
    attributes_json TEXT, dimensions_json TEXT, footnotes_json TEXT,
    value TEXT, value_status TEXT, outlier_iqr TEXT
) ON COMMIT DROP;

-- The code-list file is one line of JSON. Reading it as a single CSV field
-- with quote/delimiter characters that never occur keeps it byte-for-byte.
CREATE TEMP TABLE stg_codelists (doc JSONB) ON COMMIT DROP;

-- World Bank indicator metadata files have a trailing comma (5th empty column).
CREATE TEMP TABLE stg_indicator_meta (
    indicator_code TEXT, indicator_name TEXT, source_note TEXT,
    source_organization TEXT, empty_col TEXT
) ON COMMIT DROP;

\copy stg_countries FROM 'data/clean/countries.csv'               WITH (FORMAT csv, HEADER true)
\copy stg_crosswalk FROM 'data/clean/country_crosswalk.csv'       WITH (FORMAT csv, HEADER true)
\copy stg_wb        FROM 'data/clean/world_bank_observations.csv' WITH (FORMAT csv, HEADER true)
\copy stg_un        FROM 'data/clean/un_water_stress.csv'         WITH (FORMAT csv, HEADER true)
\copy stg_codelists FROM 'data/raw/sdg_642_codelists.json'        WITH (FORMAT csv, QUOTE E'\x01', DELIMITER E'\x02')
\copy stg_indicator_meta FROM 'data/raw/datasets/AG.LND.PRCP.MM/Metadata_Indicator_API_AG.LND.PRCP.MM_DS2_en_csv_v2_73217.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/ER.H2O.FWAG.ZS/Metadata_Indicator_API_ER.H2O.FWAG.ZS_DS2_en_csv_v2_79822.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/ER.H2O.FWDM.ZS/Metadata_Indicator_API_ER.H2O.FWDM.ZS_DS2_en_csv_v2_79815.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/ER.H2O.FWIN.ZS/Metadata_Indicator_API_ER.H2O.FWIN.ZS_DS2_en_csv_v2_79799.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/ER.H2O.FWST.ZS/Metadata_Indicator_API_ER.H2O.FWST.ZS_DS2_en_csv_v2_68530.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/ER.H2O.FWTL.K3/Metadata_Indicator_API_ER.H2O.FWTL.K3_DS2_en_csv_v2_79831.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/ER.H2O.INTR.PC/Metadata_Indicator_API_ER.H2O.INTR.PC_DS2_en_csv_v2_78953.csv' WITH (FORMAT csv, HEADER true)
\copy stg_indicator_meta FROM 'data/raw/datasets/SP.POP.TOTL/Metadata_Indicator_API_SP.POP.TOTL_DS2_en_csv_v2_58181.csv' WITH (FORMAT csv, HEADER true)

-- ---------------------------------------------------------------------------
-- 2. Lookups
-- ---------------------------------------------------------------------------
INSERT INTO region (region_name)
SELECT DISTINCT region FROM stg_countries WHERE region IS NOT NULL ORDER BY region;

-- Explicit order so Power BI can sort income groups correctly.
INSERT INTO income_level (income_id, income_name) VALUES
    (1, 'Low income'), (2, 'Lower middle income'),
    (3, 'Upper middle income'), (4, 'High income');

-- Project-defined sectors. UN "Services (G to T)" and WB "domestic" are both
-- placed under "Services & municipal" for side-by-side display only; the two
-- sources use different denominators and are never added together.
INSERT INTO sector (sector_id, sector_name, is_total) VALUES
    (1, 'All sectors', TRUE),
    (2, 'Agriculture', FALSE),
    (3, 'Industry', FALSE),
    (4, 'Services & municipal', FALSE);

-- FAO SDG 6.4.2 severity classes for total water stress (%):
-- no stress <=25, low 25-50, medium 50-75, high 75-100, critical >100.
INSERT INTO stress_level (level_id, level_name, lower_pct, upper_pct) VALUES
    (1, 'No stress', 0,   25),
    (2, 'Low',       25,  50),
    (3, 'Medium',    50,  75),
    (4, 'High',      75,  100),
    (5, 'Critical',  100, NULL);

-- UN code lists, straight from the saved API response.
CREATE TEMP VIEW codelist_codes AS
SELECT grp ->> 'id' AS list_id, c ->> 'code' AS code,
       c ->> 'description' AS description, c ->> 'sdmx' AS sdmx
FROM stg_codelists,
     LATERAL (SELECT jsonb_array_elements(doc -> 'dimensions')
              UNION ALL
              SELECT jsonb_array_elements(doc -> 'attributes')) AS g(grp),
     LATERAL jsonb_array_elements(grp -> 'codes') AS c;

INSERT INTO activity (activity_code, activity_name, sdmx_code, sector_id)
SELECT code, description, sdmx,
       CASE code WHEN 'TOTAL'                 THEN 1
                 WHEN 'ISIC4_A01_A0210_A0322' THEN 2
                 WHEN 'INDUSTRIES'            THEN 3
                 WHEN 'ISIC4_GTT'             THEN 4 END   -- NOT NULL catches new codes
FROM codelist_codes WHERE list_id = 'Activity';

INSERT INTO reporting_type     SELECT code, description FROM codelist_codes WHERE list_id = 'Reporting Type';
INSERT INTO nature             SELECT code, description FROM codelist_codes WHERE list_id = 'Nature';
INSERT INTO observation_status SELECT code, description FROM codelist_codes WHERE list_id = 'Observation Status';

-- WDI indicators: panel column names and units follow the clean data
-- dictionary in README.md; names/organisations come from WB metadata files.
INSERT INTO indicator (indicator_code, indicator_name, panel_column, unit,
                       sector_id, source_organization, source_file)
SELECT v.code, m.indicator_name, v.panel_column, v.unit, v.sector_id,
       m.source_organization, f.source_file
FROM (VALUES
        ('AG.LND.PRCP.MM', 'precipitation_mm_per_year',     'mm/year',         NULL::SMALLINT),
        ('ER.H2O.FWAG.ZS', 'agriculture_withdrawal_pct',    'percent',         2),
        ('ER.H2O.FWDM.ZS', 'domestic_withdrawal_pct',       'percent',         4),
        ('ER.H2O.FWIN.ZS', 'industry_withdrawal_pct',       'percent',         3),
        ('ER.H2O.FWST.ZS', 'water_stress_pct',              'percent',         1),
        ('ER.H2O.FWTL.K3', 'withdrawal_billion_m3',         'billion m3/year', NULL),
        ('ER.H2O.INTR.PC', 'renewable_water_m3_per_capita', 'm3/person/year',  NULL),
        ('SP.POP.TOTL',    'population',                    'people',          NULL)
     ) AS v (code, panel_column, unit, sector_id)
JOIN stg_indicator_meta m ON m.indicator_code = v.code
JOIN (SELECT DISTINCT indicator_code, source_file FROM stg_wb) f ON f.indicator_code = v.code;

-- ---------------------------------------------------------------------------
-- 3. Countries and UN areas
-- ---------------------------------------------------------------------------
INSERT INTO country (country_code, iso2_code, country_name, region_id, income_id,
                     capital_city, longitude, latitude, metadata_source)
SELECT s.country_code, s.iso2_code, s.country_name, r.region_id, i.income_id,
       s.capital_city, s.longitude::NUMERIC, s.latitude::NUMERIC, s.metadata_source
FROM stg_countries s
LEFT JOIN region       r ON r.region_name = s.region
LEFT JOIN income_level i ON i.income_name = s.income_level;

INSERT INTO un_area (un_area_code, un_area_name, area_type, country_code, mapping_method)
SELECT un_area_code::INTEGER, un_area_name, area_type, country_code, mapping_method
FROM stg_crosswalk;

-- ---------------------------------------------------------------------------
-- 4. Facts
-- ---------------------------------------------------------------------------
INSERT INTO wb_observation (country_code, indicator_code, year, raw_value, value,
                            value_status, is_outlier_iqr)
SELECT country_code, indicator_code, year::SMALLINT, raw_value, value::NUMERIC,
       value_status, outlier_iqr::BOOLEAN
FROM stg_wb;

-- The nested attributes are parsed only for the two scalar codes kept here.
-- Source text "NA" on invalid rows means "no source given", so it becomes NULL.
INSERT INTO un_stress_observation (country_code, year, activity_code, reporting_type,
                                   raw_value, value, value_status, is_outlier_iqr,
                                   nature_code, status_code, data_source)
SELECT country_code, year::SMALLINT, activity_code, reporting_type,
       raw_value, value::NUMERIC, value_status, outlier_iqr::BOOLEAN,
       attributes_json::JSONB ->> 'Nature',
       attributes_json::JSONB ->> 'Observation Status',
       NULLIF(source, 'NA')
FROM stg_un;

-- ---------------------------------------------------------------------------
-- 5. Load checks: abort (and roll back) if anything was dropped or unmapped.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
    problems TEXT := '';
BEGIN
    IF (SELECT count(*) FROM country) <> (SELECT count(*) FROM stg_countries) THEN
        problems := problems || ' country row count;'; END IF;
    IF (SELECT count(*) FROM stg_countries s WHERE s.region IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM region r WHERE r.region_name = s.region)) > 0
       OR (SELECT count(*) FROM stg_countries s WHERE s.income_level IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM income_level i WHERE i.income_name = s.income_level)) > 0 THEN
        problems := problems || ' unmapped region/income name;'; END IF;
    IF (SELECT count(*) FROM un_area) <> (SELECT count(*) FROM stg_crosswalk) THEN
        problems := problems || ' un_area row count;'; END IF;
    IF (SELECT count(*) FROM indicator) <> 8 THEN
        problems := problems || ' indicator count <> 8;'; END IF;
    IF (SELECT count(*) FROM wb_observation) <> (SELECT count(*) FROM stg_wb) THEN
        problems := problems || ' wb_observation row count;'; END IF;
    IF (SELECT count(*) FROM un_stress_observation) <> (SELECT count(*) FROM stg_un) THEN
        problems := problems || ' un_stress_observation row count;'; END IF;
    -- unit is stored once per indicator: confirm the CSV agrees row by row
    IF EXISTS (SELECT 1 FROM stg_wb s JOIN indicator i USING (indicator_code)
               WHERE s.unit <> i.unit) THEN
        problems := problems || ' WB unit disagrees with indicator table;'; END IF;
    IF problems <> '' THEN
        RAISE EXCEPTION 'Load check failed:%', problems;
    END IF;
END $$;

COMMIT;

-- Summary of what was loaded.
SELECT 'region' AS table_name, count(*) AS row_count FROM water.region
UNION ALL SELECT 'income_level',          count(*) FROM water.income_level
UNION ALL SELECT 'country',               count(*) FROM water.country
UNION ALL SELECT 'un_area',               count(*) FROM water.un_area
UNION ALL SELECT 'sector',                count(*) FROM water.sector
UNION ALL SELECT 'stress_level',          count(*) FROM water.stress_level
UNION ALL SELECT 'activity',              count(*) FROM water.activity
UNION ALL SELECT 'reporting_type',        count(*) FROM water.reporting_type
UNION ALL SELECT 'nature',                count(*) FROM water.nature
UNION ALL SELECT 'observation_status',    count(*) FROM water.observation_status
UNION ALL SELECT 'indicator',             count(*) FROM water.indicator
UNION ALL SELECT 'wb_observation',        count(*) FROM water.wb_observation
UNION ALL SELECT 'un_stress_observation', count(*) FROM water.un_stress_observation;

ANALYZE;
