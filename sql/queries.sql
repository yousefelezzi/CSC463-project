-- =============================================================================
-- CSC463 Water use and scarcity: Phase 2, analytical SQL queries
-- Guiding question: Which sectors and regions are most at risk of water stress?
--
-- Run from the repository root after schema.sql and load.sql:
--     psql -d water -v ON_ERROR_STOP=1 -f sql/queries.sql
-- Sample output of the whole file: sql/outputs/queries_output.txt
--
-- Conventions
--   * "Water stress" = UN SDG 6.4.2: freshwater withdrawal as % of available
--     renewable freshwater (after environmental flows). >100% means a country
--     withdraws more than its renewable supply.
--   * activity TOTAL overlaps its three sector activities; it is never summed
--     together with them.
--   * "Latest year" is computed from the data, never hard-coded, so the file
--     keeps working when the snapshot is refreshed. Queries mixing UN and World
--     Bank data use the latest year in which BOTH sources have values.
--   * Severity classes come from the stress_level table (FAO thresholds).
--
-- Requirement coverage
--   multi-table JOINs ....... Q1, Q3, Q4, Q6, Q7, Q8, Q9, Q11, Q12
--   GROUP BY + HAVING ....... Q2, Q8, Q9
--   subquery / CTE .......... Q1, Q3, Q5, Q6, Q7, Q8, Q10, Q11
--   window functions ........ Q3, Q4, Q5, Q6, Q8
--   VIEW for Power BI ....... Q12
-- =============================================================================

SET search_path TO water;
\pset footer off
\pset null '-'


-- -----------------------------------------------------------------------------
-- Q1. Which countries face the most severe total water stress right now?
-- Features: CTE, 4-table JOIN (observation, country, region, income_level,
--           stress_level), range join on the severity table.
-- Shows: the 15 countries with the highest total water stress in the latest UN
--        year, with their region, income group and FAO severity class.
-- -----------------------------------------------------------------------------
\echo '\n=== Q1. Top 15 countries by total water stress (latest UN year) ==='
WITH latest AS (
    SELECT max(year) AS year
    FROM un_stress_observation
    WHERE activity_code = 'TOTAL' AND value IS NOT NULL
)
SELECT u.year,
       c.country_name,
       r.region_name,
       i.income_name,
       u.value                AS total_stress_pct,
       sl.level_name          AS stress_level
FROM un_stress_observation u
JOIN latest                l  ON l.year = u.year
JOIN country               c  ON c.country_code = u.country_code
LEFT JOIN region           r  ON r.region_id = c.region_id
LEFT JOIN income_level     i  ON i.income_id = c.income_id
JOIN stress_level          sl ON (u.value > sl.lower_pct OR sl.level_id = 1)
                             AND u.value <= COALESCE(sl.upper_pct, 'Infinity')
WHERE u.activity_code = 'TOTAL'
ORDER BY u.value DESC
LIMIT 15;


-- -----------------------------------------------------------------------------
-- Q2. Which regions are most at risk overall?
-- Features: JOINs, GROUP BY with HAVING, ordered-set aggregate (median),
--           FILTER clause.
-- Shows: for each region with at least 5 reporting countries, how many
--        countries are at high or critical stress and the median stress level,
--        ranked by the share of countries at high/critical stress.
-- Median is used instead of mean because a few extreme values (e.g. Kuwait
-- >3,800%) would dominate a regional average.
-- -----------------------------------------------------------------------------
\echo '\n=== Q2. Regional risk profile (latest UN year, regions with >= 5 countries) ==='
SELECT r.region_name,
       count(*)                                                    AS countries_reporting,
       count(*) FILTER (WHERE u.value > 75)                        AS high_or_critical,
       round(100.0 * count(*) FILTER (WHERE u.value > 75) / count(*), 1)
                                                                   AS pct_high_or_critical,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY u.value)::NUMERIC, 2)
                                                                   AS median_stress_pct,
       max(u.value)                                                AS max_stress_pct
FROM un_stress_observation u
JOIN country c ON c.country_code = u.country_code
JOIN region  r ON r.region_id    = c.region_id
WHERE u.activity_code = 'TOTAL'
  AND u.value IS NOT NULL
  AND u.year = (SELECT max(year) FROM un_stress_observation
                WHERE activity_code = 'TOTAL' AND value IS NOT NULL)
GROUP BY r.region_name
HAVING count(*) >= 5
ORDER BY pct_high_or_critical DESC, median_stress_pct DESC;


-- -----------------------------------------------------------------------------
-- Q3. Which sector drives water stress in each region?
-- Features: CTEs, 5-table JOIN (observation, activity, sector, country,
--           region), window SUM() OVER (PARTITION BY country), GROUP BY.
-- Shows: among countries that are at least "low" stressed (total > 25%), the
--        average share of each country's stress caused by agriculture,
--        industry and services, so the sector most responsible in each region
--        is visible.
-- Sector values are each sector's withdrawal / total renewable resources, so
-- the three sectors add up to (approximately) the TOTAL figure. Shares are
-- computed per country first and then averaged, so one extreme country
-- (e.g. Kuwait) cannot dominate its region.
-- -----------------------------------------------------------------------------
\echo '\n=== Q3. Average sector share of water stress by region (countries > 25%, latest UN year) ==='
WITH latest AS (
    SELECT max(year) AS year FROM un_stress_observation
    WHERE activity_code = 'TOTAL' AND value IS NOT NULL
),
stressed AS (            -- countries whose total stress is above 25%
    SELECT u.country_code
    FROM un_stress_observation u JOIN latest l ON l.year = u.year
    WHERE u.activity_code = 'TOTAL' AND u.value > 25
),
country_share AS (       -- each sector's share of the country's sector total
    SELECT r.region_name, u.country_code, s.sector_name,
           u.value / NULLIF(sum(u.value) OVER (PARTITION BY u.country_code), 0) AS share
    FROM un_stress_observation u
    JOIN latest   l ON l.year = u.year
    JOIN stressed x ON x.country_code = u.country_code
    JOIN activity a ON a.activity_code = u.activity_code
    JOIN sector   s ON s.sector_id = a.sector_id AND NOT s.is_total
    JOIN country  c ON c.country_code = u.country_code
    JOIN region   r ON r.region_id = c.region_id
    WHERE u.value IS NOT NULL
)
SELECT region_name,
       sector_name,
       count(DISTINCT country_code)    AS stressed_countries,
       round(100 * avg(share), 1)      AS avg_pct_of_country_stress
FROM country_share
GROUP BY region_name, sector_name
ORDER BY region_name, avg_pct_of_country_stress DESC;


-- -----------------------------------------------------------------------------
-- Q4. Which countries are the hotspots inside each region?
-- Features: window RANK() OVER (PARTITION BY region ORDER BY ...), JOINs,
--           derived table (subquery in FROM).
-- Shows: the three most water-stressed countries in every region, so action can
--        be targeted within regions and not only at the global top list.
-- -----------------------------------------------------------------------------
\echo '\n=== Q4. Top 3 most stressed countries within each region (latest UN year) ==='
SELECT region_name, region_rank, country_name, total_stress_pct
FROM (
    SELECT r.region_name,
           c.country_name,
           u.value AS total_stress_pct,
           RANK() OVER (PARTITION BY r.region_name ORDER BY u.value DESC) AS region_rank
    FROM un_stress_observation u
    JOIN country c ON c.country_code = u.country_code
    JOIN region  r ON r.region_id    = c.region_id
    WHERE u.activity_code = 'TOTAL'
      AND u.value IS NOT NULL
      AND u.year = (SELECT max(year) FROM un_stress_observation
                    WHERE activity_code = 'TOTAL' AND value IS NOT NULL)
) ranked
WHERE region_rank <= 3
ORDER BY region_name, region_rank;


-- -----------------------------------------------------------------------------
-- Q5. Where is water stress getting worse fastest?
-- Features: CTE, window FIRST_VALUE / LAST_VALUE with an explicit frame,
--           3-year moving average (AVG OVER ROWS BETWEEN 2 PRECEDING ...),
--           window COUNT, DISTINCT ON.
-- Shows: the 10 countries whose total stress rose the most (in percentage
--        points) between their first and latest reported year, plus the
--        smoothed 3-year average for the latest year to reduce single-year
--        noise. Only countries with 20+ years of data are compared.
-- -----------------------------------------------------------------------------
\echo '\n=== Q5. Largest increases in total water stress since 2000 (countries with 20+ years) ==='
WITH series AS (
    SELECT c.country_name,
           u.year,
           u.value,
           FIRST_VALUE(u.year)  OVER w_all AS first_year,
           FIRST_VALUE(u.value) OVER w_all AS first_value,
           LAST_VALUE(u.value)  OVER w_all AS last_value,
           LAST_VALUE(u.year)   OVER w_all AS last_year,
           COUNT(*)             OVER w_all AS n_years,
           AVG(u.value) OVER (PARTITION BY u.country_code ORDER BY u.year
                              ROWS BETWEEN 2 PRECEDING AND CURRENT ROW) AS moving_avg_3y
    FROM un_stress_observation u
    JOIN country c ON c.country_code = u.country_code
    WHERE u.activity_code = 'TOTAL' AND u.value IS NOT NULL
    WINDOW w_all AS (PARTITION BY u.country_code ORDER BY u.year
                     ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
)
SELECT country_name,
       first_year,
       first_value                        AS first_stress_pct,
       year                               AS latest_year,
       last_value                         AS latest_stress_pct,
       round(last_value - first_value, 2) AS change_pp,
       round(moving_avg_3y, 2)            AS latest_3y_moving_avg
FROM series
WHERE year = last_year          -- keep one row per country: its latest year
  AND n_years >= 20
ORDER BY change_pp DESC, country_name
LIMIT 10;


-- -----------------------------------------------------------------------------
-- Q6. Which sector is the largest user of water in the most stressed countries?
-- Features: CTE, window ROW_NUMBER() to pick the top sector per country,
--           JOINs (observation, activity, sector, country, region),
--           GROUP BY with conditional counts (FILTER).
-- Shows: for countries at medium stress or worse (total > 50%), how many have
--        agriculture, industry or services as their single biggest source of
--        stress, broken down by region.
-- -----------------------------------------------------------------------------
\echo '\n=== Q6. Dominant sector in countries with total stress > 50% (latest UN year) ==='
WITH latest AS (
    SELECT max(year) AS year FROM un_stress_observation
    WHERE activity_code = 'TOTAL' AND value IS NOT NULL
),
at_risk AS (
    SELECT u.country_code FROM un_stress_observation u JOIN latest l USING (year)
    WHERE u.activity_code = 'TOTAL' AND u.value > 50
),
ranked AS (
    SELECT u.country_code, s.sector_name,
           ROW_NUMBER() OVER (PARTITION BY u.country_code ORDER BY u.value DESC) AS rn
    FROM un_stress_observation u
    JOIN latest   l ON l.year = u.year
    JOIN at_risk  x ON x.country_code = u.country_code
    JOIN activity a ON a.activity_code = u.activity_code
    JOIN sector   s ON s.sector_id = a.sector_id AND NOT s.is_total
    WHERE u.value IS NOT NULL
)
SELECT CASE WHEN GROUPING(r.region_name) = 1 THEN 'ALL REGIONS'
            ELSE COALESCE(r.region_name, '(no WB region)') END   AS region_name,
       count(*)                                                  AS countries_over_50pct,
       count(*) FILTER (WHERE k.sector_name = 'Agriculture')          AS agriculture_dominant,
       count(*) FILTER (WHERE k.sector_name = 'Industry')             AS industry_dominant,
       count(*) FILTER (WHERE k.sector_name = 'Services & municipal') AS services_dominant
FROM ranked k
JOIN country c     ON c.country_code = k.country_code
LEFT JOIN region r ON r.region_id = c.region_id
WHERE k.rn = 1
GROUP BY ROLLUP (r.region_name)
ORDER BY GROUPING(r.region_name), countries_over_50pct DESC;
-- ROLLUP adds a final "ALL REGIONS" line holding the grand total.


-- -----------------------------------------------------------------------------
-- Q7. Which countries face "double risk": high stress AND absolute scarcity?
-- Features: CTEs, scalar subquery for the latest common year, conditional
--           aggregation to pivot World Bank indicators, multi-table JOIN
--           across both sources (UN stress + WB renewable water + population).
-- Shows: countries whose withdrawals are above 75% of renewable supply AND whose
--        renewable water is below 1,000 m3 per person per year (the Falkenmark
--        "water scarcity" threshold), i.e. little water and most of it in use.
-- -----------------------------------------------------------------------------
\echo '\n=== Q7. Double risk: stress > 75% and renewable water < 1,000 m3/person (latest common year) ==='
WITH common_year AS (
    SELECT max(u.year) AS year
    FROM un_stress_observation u
    JOIN wb_observation w ON w.country_code = u.country_code AND w.year = u.year
    WHERE u.activity_code = 'TOTAL' AND u.value IS NOT NULL
      AND w.indicator_code = 'ER.H2O.INTR.PC' AND w.value IS NOT NULL
),
wb AS (
    SELECT w.country_code,
           max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.INTR.PC') AS renewable_m3_pc,
           max(w.value) FILTER (WHERE w.indicator_code = 'SP.POP.TOTL')    AS population
    FROM wb_observation w JOIN common_year y ON y.year = w.year
    GROUP BY w.country_code
)
SELECT y.year,
       c.country_name,
       r.region_name,
       u.value                          AS total_stress_pct,
       round(wb.renewable_m3_pc)        AS renewable_m3_per_person,
       round(wb.population / 1e6, 1)    AS population_millions
FROM un_stress_observation u
JOIN common_year y ON y.year = u.year
JOIN wb            ON wb.country_code = u.country_code
JOIN country c     ON c.country_code = u.country_code
LEFT JOIN region r ON r.region_id = c.region_id
WHERE u.activity_code = 'TOTAL'
  AND u.value > 75
  AND wb.renewable_m3_pc < 1000
ORDER BY wb.population DESC NULLS LAST;


-- -----------------------------------------------------------------------------
-- Q8. How many people live under each level of water stress, by region?
-- Features: CTE, JOINs across UN stress, WB population, country, region,
--           stress_level; GROUP BY with HAVING; window SUM() OVER () for the
--           share of the world total.
-- Shows: population (millions) living in countries at high or critical stress
--        per region, and that population's share of everyone covered.
-- -----------------------------------------------------------------------------
\echo '\n=== Q8. Population living under high/critical water stress by region (latest common year) ==='
WITH common_year AS (
    SELECT max(u.year) AS year
    FROM un_stress_observation u
    JOIN wb_observation w ON w.country_code = u.country_code AND w.year = u.year
    WHERE u.activity_code = 'TOTAL' AND u.value IS NOT NULL
      AND w.indicator_code = 'SP.POP.TOTL' AND w.value IS NOT NULL
),
exposure AS (
    SELECT r.region_name, sl.level_id, sl.level_name, sum(p.value) AS population
    FROM un_stress_observation u
    JOIN common_year    y  ON y.year = u.year
    JOIN wb_observation p  ON p.country_code = u.country_code AND p.year = u.year
                          AND p.indicator_code = 'SP.POP.TOTL'
    JOIN country        c  ON c.country_code = u.country_code
    JOIN region         r  ON r.region_id = c.region_id
    JOIN stress_level   sl ON (u.value > sl.lower_pct OR sl.level_id = 1)
                          AND u.value <= COALESCE(sl.upper_pct, 'Infinity')
    WHERE u.activity_code = 'TOTAL' AND p.value IS NOT NULL
    GROUP BY r.region_name, sl.level_id, sl.level_name
)
SELECT (SELECT year FROM common_year)                          AS year,
       region_name,
       round(sum(population) FILTER (WHERE level_id >= 4) / 1e6, 1)  AS pop_high_or_critical_m,
       round(sum(population) / 1e6, 1)                         AS pop_covered_m,
       round(100 * sum(population) FILTER (WHERE level_id >= 4) / sum(population), 1)
                                                               AS pct_region_pop_exposed,
       round(100 * sum(population) FILTER (WHERE level_id >= 4)
                 / sum(sum(population) FILTER (WHERE level_id >= 4)) OVER (), 1)
                                                               AS pct_of_all_exposed
FROM exposure
GROUP BY region_name
HAVING sum(population) FILTER (WHERE level_id >= 4) > 0
ORDER BY pop_high_or_critical_m DESC;


-- -----------------------------------------------------------------------------
-- Q9. How reliable are the latest figures in each region? (limitations)
-- Features: JOINs to the UN code-list tables (observation_status, nature),
--           GROUP BY with HAVING, conditional aggregation.
-- Shows: for each region, how many of the latest total-stress values are
--        reported country data versus FAO estimates or imputations, plus how
--        many were invalid, so readers know how much the answer rests on
--        modelled numbers.
-- -----------------------------------------------------------------------------
\echo '\n=== Q9. Data quality of latest total-stress values by region ==='
SELECT COALESCE(r.region_name, '(no WB region)')                     AS region_name,
       count(*)                                                      AS values_total,
       count(*) FILTER (WHERE os.description = 'Normal value')       AS normal_country_data,
       count(*) FILTER (WHERE os.description = 'Estimated value')    AS estimated,
       count(*) FILTER (WHERE os.description LIKE 'Imputed%')        AS imputed,
       count(*) FILTER (WHERE u.value_status = 'invalid')            AS invalid_or_missing,
       round(100.0 * count(*) FILTER (WHERE n.description = 'Country data') / count(*), 1)
                                                                     AS pct_country_data
FROM un_stress_observation u
JOIN observation_status os ON os.status_code = u.status_code
JOIN nature             n  ON n.nature_code  = u.nature_code
JOIN country            c  ON c.country_code = u.country_code
LEFT JOIN region        r  ON r.region_id    = c.region_id
WHERE u.activity_code = 'TOTAL'
  AND u.year = (SELECT max(year) FROM un_stress_observation WHERE activity_code = 'TOTAL')
GROUP BY r.region_name
HAVING count(*) > 0
ORDER BY pct_country_data;


-- -----------------------------------------------------------------------------
-- Q10. Do the two sources agree on total water stress? (limitations)
-- Features: CTE joining the two fact tables on the shared key
--           (country_code, year), statistical aggregates (corr, avg),
--           subquery for the largest disagreements.
-- Shows: across all country-years present in both sources, how closely the
--        World Bank stress indicator tracks the UN SDG 6.4.2 value, followed by
--        the 10 biggest disagreements in the latest common year.
-- -----------------------------------------------------------------------------
\echo '\n=== Q10a. Agreement between World Bank and UN total water stress (all common country-years) ==='
WITH pairs AS (
    SELECT u.country_code, u.year, u.value AS un_pct, w.value AS wb_pct
    FROM un_stress_observation u
    JOIN wb_observation w ON w.country_code = u.country_code AND w.year = u.year
    WHERE u.activity_code = 'TOTAL'
      AND w.indicator_code = 'ER.H2O.FWST.ZS'
      AND u.value IS NOT NULL AND w.value IS NOT NULL
)
SELECT count(*)                                         AS country_years,
       round(corr(un_pct, wb_pct)::NUMERIC, 3)          AS correlation,
       round(avg(abs(un_pct - wb_pct)), 2)              AS mean_abs_diff_pp,
       round(100.0 * count(*) FILTER (WHERE abs(un_pct - wb_pct) <= 1) / count(*), 1)
                                                        AS pct_within_1pp
FROM pairs;

\echo '\n=== Q10b. Largest UN vs World Bank disagreements (latest common year) ==='
SELECT c.country_name, d.year, d.un_pct, round(d.wb_pct, 2) AS wb_pct,
       round(d.un_pct - d.wb_pct, 2) AS difference_pp
FROM (
    SELECT u.country_code, u.year, u.value AS un_pct, w.value AS wb_pct
    FROM un_stress_observation u
    JOIN wb_observation w ON w.country_code = u.country_code AND w.year = u.year
    WHERE u.activity_code = 'TOTAL' AND w.indicator_code = 'ER.H2O.FWST.ZS'
      AND u.value IS NOT NULL AND w.value IS NOT NULL
      AND u.year = (SELECT max(w2.year) FROM wb_observation w2
                    WHERE w2.indicator_code = 'ER.H2O.FWST.ZS' AND w2.value IS NOT NULL)
) d
JOIN country c ON c.country_code = d.country_code
ORDER BY abs(d.un_pct - d.wb_pct) DESC
LIMIT 10;


-- -----------------------------------------------------------------------------
-- Q11. Which sector withdraws the most water in each region? (World Bank view)
-- Features: CTE with conditional-aggregation pivot of long WB observations,
--           JOINs, population-weighted averages.
-- Shows: the population-weighted share of freshwater withdrawals going to
--        agriculture, industry and domestic use in each region, using the most
--        recent year in which each country reports all three shares. This
--        complements Q3, which measures pressure on resources, not shares.
-- -----------------------------------------------------------------------------
\echo '\n=== Q11. Population-weighted sector withdrawal shares by region (WB, latest complete year per country) ==='
WITH shares AS (
    SELECT w.country_code, w.year,
           max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWAG.ZS') AS agri,
           max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWIN.ZS') AS ind,
           max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWDM.ZS') AS dom,
           max(w.value) FILTER (WHERE w.indicator_code = 'SP.POP.TOTL')    AS pop
    FROM wb_observation w
    WHERE w.indicator_code IN ('ER.H2O.FWAG.ZS', 'ER.H2O.FWIN.ZS', 'ER.H2O.FWDM.ZS', 'SP.POP.TOTL')
    GROUP BY w.country_code, w.year
),
latest_complete AS (            -- most recent year with all three shares + population
    SELECT DISTINCT ON (country_code) *
    FROM shares
    WHERE agri IS NOT NULL AND ind IS NOT NULL AND dom IS NOT NULL AND pop IS NOT NULL
    ORDER BY country_code, year DESC
)
SELECT r.region_name,
       count(*)                                   AS countries,
       round(sum(lc.agri * lc.pop) / sum(lc.pop), 1) AS agriculture_pct,
       round(sum(lc.ind  * lc.pop) / sum(lc.pop), 1) AS industry_pct,
       round(sum(lc.dom  * lc.pop) / sum(lc.pop), 1) AS domestic_pct
FROM latest_complete lc
JOIN country c ON c.country_code = lc.country_code
JOIN region  r ON r.region_id    = c.region_id
GROUP BY r.region_name
ORDER BY agriculture_pct DESC;


-- -----------------------------------------------------------------------------
-- Q12. Views used by Power BI (star schema)
-- Features: CREATE OR REPLACE VIEW, JOINs, range join, conditional pivot.
-- Shows: three ready-to-import views. Power BI relates
--   vw_powerbi_stress[country_code]       -> vw_powerbi_country[country_code]
--   vw_powerbi_country_year[country_code] -> vw_powerbi_country[country_code]
-- and can use water.sector / water.stress_level directly as small dimensions.
-- -----------------------------------------------------------------------------
\echo '\n=== Q12. Creating Power BI views ==='

-- Country dimension: one row per country with region and income names.
CREATE OR REPLACE VIEW vw_powerbi_country AS
SELECT c.country_code,
       c.iso2_code,
       c.country_name,
       COALESCE(r.region_name, 'Not classified') AS region_name,
       COALESCE(i.income_name, 'Not classified') AS income_name,
       i.income_id                               AS income_sort,
       c.capital_city,
       c.latitude,
       c.longitude
FROM country c
LEFT JOIN region       r ON r.region_id = c.region_id
LEFT JOIN income_level i ON i.income_id = c.income_id;

-- Fact: UN water stress per country, year and sector, with severity class.
-- Only valid values; the "All sectors" rows must not be summed with sectors.
CREATE OR REPLACE VIEW vw_powerbi_stress AS
SELECT u.country_code,
       u.year,
       s.sector_id,
       s.sector_name,
       s.is_total,
       u.value                                    AS stress_pct,
       CASE WHEN s.is_total THEN sl.level_id   END AS stress_level_id,
       CASE WHEN s.is_total THEN sl.level_name END AS stress_level,
       os.description                             AS observation_status,
       n.description                              AS data_nature,
       u.is_outlier_iqr
FROM un_stress_observation u
JOIN activity            a  ON a.activity_code = u.activity_code
JOIN sector              s  ON s.sector_id     = a.sector_id
JOIN observation_status  os ON os.status_code  = u.status_code
JOIN nature              n  ON n.nature_code   = u.nature_code
JOIN stress_level        sl ON (u.value > sl.lower_pct OR sl.level_id = 1)
                           AND u.value <= COALESCE(sl.upper_pct, 'Infinity')
WHERE u.value_status = 'observed';

-- Fact: World Bank country-year panel (wide), rebuilt from the long table.
-- Equivalent to data/clean/country_year.csv but derived, not stored.
CREATE OR REPLACE VIEW vw_powerbi_country_year AS
SELECT w.country_code,
       w.year,
       max(w.value) FILTER (WHERE w.indicator_code = 'AG.LND.PRCP.MM') AS precipitation_mm_per_year,
       max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWAG.ZS') AS agriculture_withdrawal_pct,
       max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWDM.ZS') AS domestic_withdrawal_pct,
       max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWIN.ZS') AS industry_withdrawal_pct,
       max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWST.ZS') AS water_stress_pct,
       max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.FWTL.K3') AS withdrawal_billion_m3,
       max(w.value) FILTER (WHERE w.indicator_code = 'ER.H2O.INTR.PC') AS renewable_water_m3_per_capita,
       max(w.value) FILTER (WHERE w.indicator_code = 'SP.POP.TOTL')    AS population
FROM wb_observation w
GROUP BY w.country_code, w.year
HAVING count(w.value) > 0;           -- skip country-years with no data at all

\echo '\n=== Q12 check. Sample rows from vw_powerbi_stress joined to vw_powerbi_country ==='
SELECT pc.country_name, pc.region_name, ps.year, ps.sector_name, ps.stress_pct, ps.stress_level
FROM vw_powerbi_stress ps
JOIN vw_powerbi_country pc USING (country_code)
WHERE ps.country_code = 'EGY' AND ps.year = (SELECT max(year) FROM vw_powerbi_stress)
ORDER BY ps.sector_id;
