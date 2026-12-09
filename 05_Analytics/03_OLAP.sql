-- =====================================================================================
-- PSX Market Risk Data Warehouse - Phase 3
-- 03_OLAP.sql : Multidimensional OLAP Queries (ROLLUP, CUBE, GROUPING SETS)
-- Author : Hassan Shakil (24L-2521)
-- Run after: Phase 2 load (warehouse.sql -> 05_dimensions.sql -> 06_facts.sql)
-- SQL features: ROLLUP, CUBE, GROUPING SETS, GROUPING(), GROUPING_ID(), and Pivot.
-- Note: Unknown members (key -1) are excluded from OLAP aggregations.
-- =====================================================================================


-- =====================================================================================
-- OLAP 1: ROLLUP on Sector Hierarchy (Sector Group -> Sector -> Stock)
-- Mirrors lab hierarchy: Region -> Category -> Product
-- Produces 4 levels: Stock Detail, Sector Subtotal, Sector Group Subtotal, Grand Total
-- =====================================================================================
SELECT GROUPING(sec.sector_group) AS g_group,
       GROUPING(sec.sector_name)  AS g_sector,
       GROUPING(st.symbol)        AS g_stock,
       GROUPING_ID(sec.sector_group, sec.sector_name, st.symbol) AS grouping_id,
       CASE GROUPING_ID(sec.sector_group, sec.sector_name, st.symbol)
           WHEN 0 THEN 'Stock Detail'
           WHEN 1 THEN 'Sector Subtotal'
           WHEN 3 THEN 'Sector Group Subtotal'
           WHEN 7 THEN 'Grand Total (All PSX)'
       END AS hierarchy_level,
       COALESCE(sec.sector_group, 'ALL GROUPS')  AS sector_group,
       COALESCE(sec.sector_name,  'ALL SECTORS') AS sector_name,
       COALESCE(st.symbol,        'ALL STOCKS')  AS symbol,
       COUNT(*)                                  AS stock_days,
       SUM(f.volume)                             AS total_volume,
       ROUND((AVG(f.volatility_20d) * 100)::NUMERIC, 2) AS avg_vol_20d_pct,
       ROUND((COUNT(*) FILTER (WHERE rt.tier_name = 'High')::DOUBLE PRECISION
              / NULLIF(COUNT(f.risk_percentile), 0) * 100)::NUMERIC, 1) AS high_tier_share_pct
FROM project_dw.fact_daily_stock_price f
JOIN project_dw.dim_stock     st  ON st.stock_key     = f.stock_key
JOIN project_dw.dim_sector    sec ON sec.sector_key   = st.sector_key
JOIN project_dw.dim_risk_tier rt  ON rt.risk_tier_key = f.risk_tier_key
WHERE f.date_key > 0
  AND f.stock_key > 0
  AND sec.sector_key > 0
  AND sec.sector_group <> 'Legacy'
GROUP BY ROLLUP (sec.sector_group, sec.sector_name, st.symbol)
HAVING GROUPING_ID(sec.sector_group, sec.sector_name, st.symbol) IN (1, 3, 7)
ORDER BY grouping_id DESC, total_volume DESC;

-- 1B. Full 4-level ROLLUP sample restricted to Commercial Banks & Cement for readable viva display
SELECT CASE GROUPING_ID(sec.sector_group, sec.sector_name, st.symbol)
           WHEN 0 THEN 'Stock Detail'
           WHEN 1 THEN 'Sector Subtotal'
           WHEN 3 THEN 'Sector Group Subtotal'
           WHEN 7 THEN 'Grand Total'
       END AS hierarchy_level,
       COALESCE(sec.sector_group, 'ALL') AS sector_group,
       COALESCE(sec.sector_name,  'ALL') AS sector_name,
       COALESCE(st.symbol,        'ALL') AS symbol,
       COUNT(*)                          AS stock_days,
       SUM(f.volume)                     AS total_volume,
       ROUND((AVG(f.volatility_20d) * 100)::NUMERIC, 2) AS avg_vol_20d_pct
FROM project_dw.fact_daily_stock_price f
JOIN project_dw.dim_stock  st  ON st.stock_key  = f.stock_key
JOIN project_dw.dim_sector sec ON sec.sector_key = st.sector_key
WHERE f.date_key > 0
  AND f.stock_key > 0
  AND sec.sector_name IN ('Commercial Banks', 'Cement')
GROUP BY ROLLUP (sec.sector_group, sec.sector_name, st.symbol)
ORDER BY GROUPING(sec.sector_group), sec.sector_group,
         GROUPING(sec.sector_name),  sec.sector_name,
         GROUPING(st.symbol),        total_volume DESC;


-- =====================================================================================
-- OLAP 2: ROLLUP on Time Hierarchy (Year -> Quarter -> Month)
-- Produces Monthly Detail, Quarterly Subtotal, Annual Subtotal, and 11-Year Grand Total
-- =====================================================================================
SELECT GROUPING_ID(d.year, d.quarter, d.month) AS grouping_id,
       CASE GROUPING_ID(d.year, d.quarter, d.month)
           WHEN 0 THEN 'Month Detail'
           WHEN 1 THEN 'Quarter Subtotal'
           WHEN 3 THEN 'Year Subtotal'
           WHEN 7 THEN 'Grand Total (2015-2026)'
       END AS time_level,
       COALESCE(d.year::TEXT,    'ALL YEARS')    AS year,
       COALESCE(d.quarter::TEXT, 'ALL QUARTERS') AS quarter,
       COALESCE(d.month::TEXT,   'ALL MONTHS')   AS month,
       COUNT(*)                                  AS trading_days,
       SUM(f.total_volume)                       AS total_volume,
       ROUND(((EXP(SUM(f.market_return)) - 1) * 100)::NUMERIC, 2) AS compounded_return_pct,
       ROUND((AVG(f.market_volatility_20d) * 100)::NUMERIC, 2)    AS avg_market_vol_20d_pct,
       ROUND((AVG(f.pct_stocks_high_risk) * 100)::NUMERIC, 1)     AS avg_high_risk_share_pct
FROM project_dw.fact_market_daily f
JOIN project_dw.dim_date d ON d.date_key = f.date_key
WHERE f.date_key > 0
GROUP BY ROLLUP (d.year, d.quarter, d.month)
HAVING GROUPING_ID(d.year, d.quarter, d.month) IN (1, 3, 7)
ORDER BY d.year NULLS LAST, d.quarter NULLS LAST, d.month NULLS LAST;


-- =====================================================================================
-- OLAP 3: CUBE on Sector Group x Risk Tier
-- Mirrors lab requirement: CUBE(Region, Channel) -> all 2^2 = 4 grouping combinations
-- Shows volume and risk-tier distribution across security types and overall
-- =====================================================================================
SELECT GROUPING(sec.sector_group) AS g_group,
       GROUPING(rt.tier_name)     AS g_tier,
       GROUPING_ID(sec.sector_group, rt.tier_name) AS grouping_id,
       CASE GROUPING_ID(sec.sector_group, rt.tier_name)
           WHEN 0 THEN 'Group x Tier'
           WHEN 1 THEN 'Sector Group Total'
           WHEN 2 THEN 'Risk Tier Total'
           WHEN 3 THEN 'Grand Total'
       END AS cube_slice,
       COALESCE(sec.sector_group, 'ALL GROUPS') AS sector_group,
       COALESCE(rt.tier_name,     'ALL TIERS')  AS risk_tier,
       COUNT(*)                                 AS stock_days,
       SUM(f.volume)                            AS total_volume,
       ROUND((AVG(f.volatility_20d) * 100)::NUMERIC, 2) AS avg_vol_20d_pct,
       ROUND((AVG(f.daily_log_return) * 100)::NUMERIC, 4) AS avg_daily_log_ret_pct
FROM project_dw.fact_daily_stock_price f
JOIN project_dw.dim_stock     st  ON st.stock_key     = f.stock_key
JOIN project_dw.dim_sector    sec ON sec.sector_key   = st.sector_key
JOIN project_dw.dim_risk_tier rt  ON rt.risk_tier_key = f.risk_tier_key
WHERE f.date_key > 0
  AND f.stock_key > 0
  AND sec.sector_key > 0
  AND rt.risk_tier_key > 0
GROUP BY CUBE (sec.sector_group, rt.tier_name)
ORDER BY grouping_id, sec.sector_group NULLS LAST, rt.tier_name NULLS LAST;


-- =====================================================================================
-- OLAP 4: CUBE on Year x Policy Action (SBP Monetary Policy Cross-Tab)
-- Produces every (Year, Action), Year Subtotal, Action Subtotal, and Grand Total
-- =====================================================================================
SELECT CASE GROUPING_ID(d.year, pa.action_name)
           WHEN 0 THEN 'Year x Action'
           WHEN 1 THEN 'Year Total'
           WHEN 2 THEN 'Action Total'
           WHEN 3 THEN 'Grand Total (All Decisions)'
       END AS cube_slice,
       COALESCE(d.year::TEXT,    'ALL YEARS')   AS decision_year,
       COALESCE(pa.action_name,  'ALL ACTIONS') AS policy_action,
       COUNT(*)                                 AS decisions_count,
       SUM(p.change_bps)                        AS net_change_bps,
       ROUND(AVG(p.change_bps)::NUMERIC, 1)     AS avg_change_bps,
       MIN(p.policy_rate_pct)                   AS min_policy_rate_pct,
       MAX(p.policy_rate_pct)                   AS max_policy_rate_pct
FROM project_dw.fact_policy_decision p
JOIN project_dw.dim_date          d  ON d.date_key          = p.date_key
JOIN project_dw.dim_policy_action pa ON pa.policy_action_key = p.policy_action_key
WHERE p.date_key > 0
  AND pa.policy_action_key > 0
GROUP BY CUBE (d.year, pa.action_name)
ORDER BY GROUPING_ID(d.year, pa.action_name), d.year NULLS LAST, pa.action_name NULLS LAST;


-- =====================================================================================
-- OLAP 5: GROUPING SETS on Market Events (Custom Analytical Slices)
-- Computes Event Category x Year, Event Category x Sector Group, Category Totals,
-- and Grand Total in a single scan without unneeded cross-combinations.
-- =====================================================================================
SELECT GROUPING_ID(d.year, sec.sector_group, et.event_category) AS grouping_id,
       CASE GROUPING_ID(d.year, sec.sector_group, et.event_category)
           WHEN 2 THEN 'Year x Event Category'
           WHEN 4 THEN 'Sector Group x Event Category'
           WHEN 6 THEN 'Event Category Total'
           WHEN 7 THEN 'Grand Total (All Events)'
       END AS slice_type,
       COALESCE(d.year::TEXT,       'ALL YEARS')      AS year,
       COALESCE(sec.sector_group,   'ALL GROUPS')     AS sector_group,
       COALESCE(et.event_category,  'ALL CATEGORIES') AS event_category,
       COUNT(*)                                       AS event_count,
       COUNT(DISTINCT st.symbol)                      AS distinct_stocks_affected
FROM project_dw.fact_market_event e
JOIN project_dw.dim_date       d   ON d.date_key       = e.date_key
JOIN project_dw.dim_event_type et  ON et.event_type_key = e.event_type_key
JOIN project_dw.dim_stock      st  ON st.stock_key     = e.stock_key
JOIN project_dw.dim_sector     sec ON sec.sector_key   = st.sector_key
WHERE e.date_key > 0
  AND e.stock_key > 0
  AND et.event_type_key > 0
GROUP BY GROUPING SETS (
    (d.year, et.event_category),
    (sec.sector_group, et.event_category),
    (et.event_category),
    ()
)
ORDER BY grouping_id DESC, year NULLS LAST, sector_group NULLS LAST, event_count DESC;


-- =====================================================================================
-- OLAP 6: Cross-Tab Pivot — Risk Tier Breakdown by Sector (using FILTER pivot)
-- Classic OLAP Slice & Pivot comparing stock-day distribution across tiers per sector
-- =====================================================================================
SELECT COALESCE(sec.sector_name,  'ALL SECTORS (GRAND TOTAL)') AS sector_name,
       COALESCE(sec.sector_group, 'ALL GROUPS')                AS sector_group,
       COUNT(*)                                                AS total_stock_days,
       COUNT(*) FILTER (WHERE rt.tier_name = 'Low')            AS low_risk_days,
       COUNT(*) FILTER (WHERE rt.tier_name = 'Medium')         AS medium_risk_days,
       COUNT(*) FILTER (WHERE rt.tier_name = 'High')           AS high_risk_days,
       COUNT(*) FILTER (WHERE rt.tier_name = 'Not Rated')      AS not_rated_days,
       ROUND((COUNT(*) FILTER (WHERE rt.tier_name = 'High')::DOUBLE PRECISION
              / NULLIF(COUNT(f.risk_percentile), 0) * 100)::NUMERIC, 1) AS high_risk_share_pct,
       ROUND((AVG(f.volatility_20d) * 100)::NUMERIC, 2)        AS avg_volatility_20d_pct
FROM project_dw.fact_daily_stock_price f
JOIN project_dw.dim_stock     st  ON st.stock_key     = f.stock_key
JOIN project_dw.dim_sector    sec ON sec.sector_key   = st.sector_key
JOIN project_dw.dim_risk_tier rt  ON rt.risk_tier_key = f.risk_tier_key
WHERE f.date_key > 0
  AND f.stock_key > 0
  AND sec.sector_group <> 'Legacy'
GROUP BY ROLLUP (sec.sector_group, sec.sector_name)
HAVING GROUPING_ID(sec.sector_group, sec.sector_name) IN (0, 3)
ORDER BY GROUPING_ID(sec.sector_group, sec.sector_name), high_risk_share_pct DESC NULLS LAST;
