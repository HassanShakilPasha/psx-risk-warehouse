-- =====================================================================================
-- PSX Market Risk Data Warehouse - Phase 3
-- 01_Views.sql : reporting views in project_reporting (the layer Power BI reads)
-- Run after the Phase 2 load (warehouse.sql -> 05_dimensions.sql -> 06_facts.sql).
-- Safe to re-run: every view is dropped and re-created.
--
-- Lab view                -> PSX view (same role, our business domain)
--   vw_monthly_sales      -> vw_monthly_market      (month | volume | return | growth)
--   vw_customer_analysis  -> vw_sector_risk         (segment analysis: sector x month)
--   vw_product_performance-> vw_stock_performance   (one row per stock)
-- Supporting views for the dashboard and the policy questions (Q8-Q10):
--   vw_dim_month, vw_market_daily, vw_policy_impact, vw_sector_policy_window,
--   vw_sector_rate_sensitivity, vw_market_events_monthly
--
-- Notes on measures
--   * market_return / avg_return in the facts are equal-weighted mean DAILY LOG returns.
--     Log returns add up over time, so a period return = EXP(SUM(daily log return)) - 1.
--   * volatility_20d is annualised (stddev of 20 daily log returns x SQRT(252)).
--   * Unknown members (key -1) are excluded from reporting.
-- =====================================================================================

CREATE SCHEMA IF NOT EXISTS project_reporting;

-- -------------------------------------------------------------------------------------
-- vw_dim_month : one row per calendar month that has trading data.
-- Used in Power BI as the shared month/year dimension for all monthly views.
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_dim_month CASCADE;
CREATE VIEW project_reporting.vw_dim_month AS
SELECT d.year_month,
       d.year,
       d.quarter,
       d.month,
       MIN(d.month_name)                     AS month_name,
       LEFT(MIN(d.month_name), 3)            AS month_short,
       MIN(d.full_date)                      AS month_start,
       MAX(d.full_date)                      AS month_end,
       COUNT(*) FILTER (WHERE d.is_trading_day) AS trading_days
FROM project_dw.dim_date d
WHERE d.date_key > 0
  AND d.year_month IN (SELECT DISTINCT dd.year_month
                       FROM project_dw.fact_market_daily f
                       JOIN project_dw.dim_date dd ON dd.date_key = f.date_key)
GROUP BY d.year_month, d.year, d.quarter, d.month;

-- -------------------------------------------------------------------------------------
-- vw_market_daily : fact_market_daily with readable dates and the SBP rate in force.
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_market_daily CASCADE;
CREATE VIEW project_reporting.vw_market_daily AS
SELECT d.full_date,
       d.date_key,
       d.year,
       d.quarter,
       d.year_month,
       f.stocks_listed,
       f.stocks_traded,
       f.advancers,
       f.decliners,
       f.total_volume,
       f.market_return,
       f.market_volatility_20d,
       f.median_stock_volatility_20d,
       f.pct_stocks_high_risk,
       f.advancers::DOUBLE PRECISION / NULLIF(f.decliners, 0) AS advance_decline_ratio,
       -- policy rate in force on that day = latest decision on or before the date
       (SELECT p.policy_rate_pct
        FROM project_dw.fact_policy_decision p
        WHERE p.date_key <= f.date_key AND p.date_key > 0
        ORDER BY p.date_key DESC
        LIMIT 1)                                               AS policy_rate_pct
FROM project_dw.fact_market_daily f
JOIN project_dw.dim_date d ON d.date_key = f.date_key
WHERE f.date_key > 0;

-- -------------------------------------------------------------------------------------
-- vw_monthly_market  (lab: vw_monthly_sales)
-- Month | volume | growth | market return | volatility | breadth | policy rate
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_monthly_market CASCADE;
CREATE VIEW project_reporting.vw_monthly_market AS
WITH m AS (
    SELECT d.year,
           d.month,
           d.year_month,
           MAX(f.date_key)                       AS month_end_key,
           COUNT(*)                              AS trading_days,
           SUM(f.total_volume)                   AS total_volume,
           ROUND(AVG(f.total_volume))            AS avg_daily_volume,
           ROUND(AVG(f.stocks_listed))           AS avg_stocks_listed,
           ROUND(AVG(f.stocks_traded))           AS avg_stocks_traded,
           SUM(f.advancers)                      AS advancers,
           SUM(f.decliners)                      AS decliners,
           EXP(SUM(f.market_return)) - 1         AS market_return,
           AVG(f.market_volatility_20d)          AS avg_market_volatility_20d,
           MAX(f.market_volatility_20d)          AS max_market_volatility_20d,
           AVG(f.median_stock_volatility_20d)    AS avg_median_stock_volatility_20d,
           AVG(f.pct_stocks_high_risk)           AS avg_pct_stocks_high_risk
    FROM project_dw.fact_market_daily f
    JOIN project_dw.dim_date d ON d.date_key = f.date_key
    WHERE f.date_key > 0
    GROUP BY d.year, d.month, d.year_month
)
SELECT m.year,
       m.month,
       m.year_month,
       m.trading_days,
       m.total_volume,
       m.avg_daily_volume,
       LAG(m.total_volume) OVER w                                            AS prev_month_volume,
       (m.total_volume - LAG(m.total_volume) OVER w)::DOUBLE PRECISION
           / NULLIF(LAG(m.total_volume) OVER w, 0)                           AS volume_growth_pct,
       m.avg_stocks_listed,
       m.avg_stocks_traded,
       m.advancers,
       m.decliners,
       m.advancers::DOUBLE PRECISION / NULLIF(m.decliners, 0)                AS advance_decline_ratio,
       m.market_return,
       m.avg_market_volatility_20d,
       m.avg_market_volatility_20d - LAG(m.avg_market_volatility_20d) OVER w AS volatility_change,
       m.max_market_volatility_20d,
       m.avg_median_stock_volatility_20d,
       m.avg_pct_stocks_high_risk,
       (SELECT p.policy_rate_pct
        FROM project_dw.fact_policy_decision p
        WHERE p.date_key <= m.month_end_key AND p.date_key > 0
        ORDER BY p.date_key DESC
        LIMIT 1)                                                             AS policy_rate_pct
FROM m
WINDOW w AS (ORDER BY m.year, m.month);

-- -------------------------------------------------------------------------------------
-- vw_sector_risk  (lab: vw_customer_analysis -> segment analysis)
-- One row per sector per month.
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_sector_risk CASCADE;
CREATE VIEW project_reporting.vw_sector_risk AS
SELECT d.year,
       d.month,
       d.year_month,
       s.sector_key,
       s.sector_code,
       s.sector_name,
       s.sector_group,
       COUNT(*)                                     AS trading_days,
       ROUND(AVG(f.stocks_traded), 1)               AS avg_stocks_traded,
       SUM(f.sector_volume)                         AS sector_volume,
       SUM(f.sector_volume)::DOUBLE PRECISION
           / NULLIF(SUM(SUM(f.sector_volume)) OVER (PARTITION BY d.year_month), 0) AS volume_share,
       EXP(SUM(f.avg_return)) - 1                   AS sector_return,
       AVG(f.avg_volatility_20d)                    AS avg_volatility_20d,
       AVG(f.pct_high_risk)                         AS avg_pct_high_risk,
       RANK() OVER (PARTITION BY d.year_month
                    ORDER BY AVG(f.avg_volatility_20d) DESC NULLS LAST) AS volatility_rank_in_month
FROM project_dw.fact_sector_daily f
JOIN project_dw.dim_date   d ON d.date_key   = f.date_key
JOIN project_dw.dim_sector s ON s.sector_key = f.sector_key
WHERE f.date_key > 0 AND f.sector_key > 0
GROUP BY d.year, d.month, d.year_month, s.sector_key, s.sector_code, s.sector_name, s.sector_group;

-- -------------------------------------------------------------------------------------
-- vw_stock_performance  (lab: vw_product_performance)
-- One row per stock symbol over its whole history (all SCD2 versions combined);
-- descriptive attributes come from the current version.
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_stock_performance CASCADE;
CREATE VIEW project_reporting.vw_stock_performance AS
WITH f AS (
    SELECT s.symbol, f.date_key, f.close_price, f.volume, f.is_traded,
           f.daily_log_return, f.volatility_20d, f.risk_percentile, rt.tier_name
    FROM project_dw.fact_daily_stock_price f
    JOIN project_dw.dim_stock     s  ON s.stock_key      = f.stock_key
    JOIN project_dw.dim_risk_tier rt ON rt.risk_tier_key = f.risk_tier_key
    WHERE f.stock_key > 0 AND f.date_key > 0
),
agg AS (
    SELECT symbol,
           COUNT(*)                                          AS days_listed,
           COUNT(*) FILTER (WHERE is_traded)                 AS days_traded,
           SUM(volume)                                       AS total_volume,
           ROUND(AVG(volume) FILTER (WHERE is_traded))       AS avg_volume_when_traded,
           EXP(SUM(daily_log_return)) - 1                    AS total_return,
           STDDEV_SAMP(daily_log_return) * SQRT(252)         AS lifetime_volatility,
           AVG(volatility_20d)                               AS avg_volatility_20d,
           COUNT(*) FILTER (WHERE tier_name = 'High')        AS days_high_risk,
           COUNT(*) FILTER (WHERE tier_name IN ('Low', 'Medium', 'High')) AS days_rated
    FROM f
    GROUP BY symbol
),
latest AS (
    SELECT DISTINCT ON (symbol)
           symbol, date_key AS last_date_key, close_price AS last_close,
           volatility_20d AS last_volatility_20d, risk_percentile AS last_risk_percentile,
           tier_name AS last_risk_tier
    FROM f
    ORDER BY symbol, date_key DESC
),
ev AS (
    SELECT s.symbol,
           COUNT(*) FILTER (WHERE et.event_type_code = 'PRICE_ADJ')  AS price_adj_events,
           COUNT(*) FILTER (WHERE et.event_type_code = 'LIMIT_UP')   AS limit_up_events,
           COUNT(*) FILTER (WHERE et.event_type_code = 'LIMIT_DOWN') AS limit_down_events,
           COUNT(*) FILTER (WHERE et.event_type_code = 'NO_TRADE')   AS no_trade_days
    FROM project_dw.fact_market_event e
    JOIN project_dw.dim_stock      s  ON s.stock_key       = e.stock_key
    JOIN project_dw.dim_event_type et ON et.event_type_key = e.event_type_key
    GROUP BY s.symbol
)
SELECT cur.stock_key                    AS current_stock_key,
       cur.symbol,
       cur.company_name,
       sec.sector_code,
       sec.sector_name,
       sec.sector_group,
       cur.first_trade_date,
       cur.last_trade_date,
       cur.is_active,
       a.days_listed,
       a.days_traded,
       a.days_traded::DOUBLE PRECISION / NULLIF(a.days_listed, 0)  AS pct_days_traded,
       a.total_volume,
       a.avg_volume_when_traded,
       a.total_return,
       a.lifetime_volatility,
       a.avg_volatility_20d,
       a.days_high_risk,
       a.days_rated,
       a.days_high_risk::DOUBLE PRECISION / NULLIF(a.days_rated, 0) AS pct_days_high_risk,
       TO_DATE(l.last_date_key::TEXT, 'YYYYMMDD')                    AS last_date,
       l.last_close,
       l.last_volatility_20d,
       l.last_risk_percentile,
       l.last_risk_tier,
       COALESCE(ev.price_adj_events, 0)  AS price_adj_events,
       COALESCE(ev.limit_up_events, 0)   AS limit_up_events,
       COALESCE(ev.limit_down_events, 0) AS limit_down_events,
       COALESCE(ev.no_trade_days, 0)     AS no_trade_days
FROM project_dw.dim_stock cur
JOIN project_dw.dim_sector sec ON sec.sector_key = cur.sector_key
JOIN agg    a ON a.symbol = cur.symbol
JOIN latest l ON l.symbol = cur.symbol
LEFT JOIN ev  ON ev.symbol = cur.symbol
WHERE cur.is_current AND cur.stock_key > 0;

-- -------------------------------------------------------------------------------------
-- vw_policy_impact : one row per SBP decision with the market 10 trading days
-- before vs after (Q8, Q9). Day 0 = first trading day on/after the effective date.
--   before window = days -10 .. -1      after window = days 0 .. +9
-- Only decisions that fall inside the market data period are included.
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_policy_impact CASCADE;
CREATE VIEW project_reporting.vw_policy_impact AS
WITH md AS (
    SELECT f.date_key, f.market_return, f.market_volatility_20d, f.median_stock_volatility_20d,
           f.advancers, f.decliners,
           ROW_NUMBER() OVER (ORDER BY f.date_key) AS td
    FROM project_dw.fact_market_daily f
    WHERE f.date_key > 0
),
dec AS (
    SELECT p.date_key, a.action_name, p.policy_rate_pct, p.previous_rate_pct, p.change_bps,
           (SELECT MIN(md.td) FROM md WHERE md.date_key >= p.date_key) AS td0
    FROM project_dw.fact_policy_decision p
    JOIN project_dw.dim_policy_action a ON a.policy_action_key = p.policy_action_key
    WHERE p.date_key >= (SELECT MIN(date_key) FROM md)
)
SELECT TO_DATE(dec.date_key::TEXT, 'YYYYMMDD')                               AS decision_date,
       dec.date_key,
       EXTRACT(YEAR FROM TO_DATE(dec.date_key::TEXT, 'YYYYMMDD'))::INT        AS decision_year,
       dec.action_name,
       dec.previous_rate_pct,
       dec.policy_rate_pct,
       dec.change_bps,
       w.days_before,
       w.days_after,
       w.return_10d_before,
       w.return_10d_after,
       w.vol20_before,
       w.vol20_after,
       w.vol20_after - w.vol20_before                                        AS vol20_change,
       w.realized_vol_before,
       w.realized_vol_after,
       w.realized_vol_after - w.realized_vol_before                          AS realized_vol_change,
       w.adv_dec_ratio_after
FROM dec
CROSS JOIN LATERAL (
    SELECT COUNT(*) FILTER (WHERE md.td <  dec.td0)                                   AS days_before,
           COUNT(*) FILTER (WHERE md.td >= dec.td0)                                   AS days_after,
           EXP(SUM(md.market_return) FILTER (WHERE md.td <  dec.td0)) - 1             AS return_10d_before,
           EXP(SUM(md.market_return) FILTER (WHERE md.td >= dec.td0)) - 1             AS return_10d_after,
           AVG(md.market_volatility_20d) FILTER (WHERE md.td <  dec.td0)              AS vol20_before,
           AVG(md.market_volatility_20d) FILTER (WHERE md.td >= dec.td0)              AS vol20_after,
           STDDEV_SAMP(md.market_return) FILTER (WHERE md.td <  dec.td0) * SQRT(252)  AS realized_vol_before,
           STDDEV_SAMP(md.market_return) FILTER (WHERE md.td >= dec.td0) * SQRT(252)  AS realized_vol_after,
           SUM(md.advancers) FILTER (WHERE md.td >= dec.td0)::DOUBLE PRECISION
               / NULLIF(SUM(md.decliners) FILTER (WHERE md.td >= dec.td0), 0)         AS adv_dec_ratio_after
    FROM md
    WHERE md.td BETWEEN dec.td0 - 10 AND dec.td0 + 9
) w;

-- -------------------------------------------------------------------------------------
-- vw_sector_policy_window : one row per SBP decision per sector (Q10).
-- Sector return over the 10 trading days starting on the decision day, compared
-- with the whole market over the same days (excess return = sector - market).
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_sector_policy_window CASCADE;
CREATE VIEW project_reporting.vw_sector_policy_window AS
WITH md AS (
    SELECT f.date_key, f.market_return, ROW_NUMBER() OVER (ORDER BY f.date_key) AS td
    FROM project_dw.fact_market_daily f
    WHERE f.date_key > 0
),
dec AS (
    SELECT p.date_key, a.action_name, p.change_bps, p.policy_rate_pct,
           (SELECT MIN(md.td) FROM md WHERE md.date_key >= p.date_key) AS td0
    FROM project_dw.fact_policy_decision p
    JOIN project_dw.dim_policy_action a ON a.policy_action_key = p.policy_action_key
    WHERE p.date_key >= (SELECT MIN(date_key) FROM md)
),
mkt AS (
    SELECT dec.date_key, EXP(SUM(md.market_return)) - 1 AS market_return_10d
    FROM dec
    JOIN md ON md.td BETWEEN dec.td0 AND dec.td0 + 9
    GROUP BY dec.date_key
)
SELECT TO_DATE(dec.date_key::TEXT, 'YYYYMMDD')     AS decision_date,
       dec.date_key                                AS decision_date_key,
       dec.action_name,
       dec.change_bps,
       dec.policy_rate_pct,
       s.sector_key,
       s.sector_name,
       s.sector_group,
       COUNT(*)                                    AS days_in_window,
       EXP(SUM(sd.avg_return)) - 1                 AS sector_return_10d,
       MIN(mkt.market_return_10d)                  AS market_return_10d,
       EXP(SUM(sd.avg_return)) - 1 - MIN(mkt.market_return_10d) AS excess_return_10d,
       AVG(sd.avg_volatility_20d)                  AS sector_vol20_after
FROM dec
JOIN md  ON md.td BETWEEN dec.td0 AND dec.td0 + 9
JOIN project_dw.fact_sector_daily sd ON sd.date_key = md.date_key
JOIN project_dw.dim_sector s         ON s.sector_key = sd.sector_key
JOIN mkt ON mkt.date_key = dec.date_key
WHERE sd.sector_key > 0
GROUP BY dec.date_key, dec.action_name, dec.change_bps, dec.policy_rate_pct,
         s.sector_key, s.sector_name, s.sector_group;

-- -------------------------------------------------------------------------------------
-- vw_sector_rate_sensitivity : one row per sector summarising vw_sector_policy_window
-- (Decision page). Only full 10-day windows; sectors need >= 5 hike and >= 5 cut windows.
-- cut_minus_hike > 0  -> sector beats the market more after rate CUTS (rate-cut winner)
-- cut_minus_hike < 0  -> sector holds up better after rate HIKES
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_sector_rate_sensitivity CASCADE;
CREATE VIEW project_reporting.vw_sector_rate_sensitivity AS
WITH s AS (
    SELECT sector_name, sector_group,
           COUNT(*) FILTER (WHERE action_name = 'Hike')                AS hike_windows,
           COUNT(*) FILTER (WHERE action_name = 'Cut')                 AS cut_windows,
           AVG(sector_return_10d) FILTER (WHERE action_name = 'Hike')  AS avg_return_after_hike,
           AVG(sector_return_10d) FILTER (WHERE action_name = 'Cut')   AS avg_return_after_cut,
           AVG(excess_return_10d) FILTER (WHERE action_name = 'Hike')  AS excess_after_hike,
           AVG(excess_return_10d) FILTER (WHERE action_name = 'Cut')   AS excess_after_cut
    FROM project_reporting.vw_sector_policy_window
    WHERE days_in_window = 10
    GROUP BY sector_name, sector_group
)
SELECT s.*,
       excess_after_cut - excess_after_hike AS cut_minus_hike,
       CASE WHEN excess_after_cut - excess_after_hike > 0 THEN 'Rate-cut winner'
            ELSE 'Holds up in hikes' END    AS rate_profile
FROM s
WHERE hike_windows >= 5 AND cut_windows >= 5;

-- -------------------------------------------------------------------------------------
-- vw_market_events_monthly : event counts per month per event type (Q13, Q14).
-- -------------------------------------------------------------------------------------
DROP VIEW IF EXISTS project_reporting.vw_market_events_monthly CASCADE;
CREATE VIEW project_reporting.vw_market_events_monthly AS
SELECT d.year,
       d.month,
       d.year_month,
       et.event_type_code,
       et.event_type_name,
       et.event_category,
       COUNT(*)                                     AS events,
       COUNT(DISTINCT s.symbol)                     AS stocks_affected
FROM project_dw.fact_market_event e
JOIN project_dw.dim_date       d  ON d.date_key        = e.date_key
JOIN project_dw.dim_event_type et ON et.event_type_key = e.event_type_key
JOIN project_dw.dim_stock      s  ON s.stock_key       = e.stock_key
WHERE e.date_key > 0
GROUP BY d.year, d.month, d.year_month, et.event_type_code, et.event_type_name, et.event_category;

-- -------------------------------------------------------------------------------------
-- Quick check: row count of every reporting view
-- -------------------------------------------------------------------------------------
SELECT 'vw_dim_month' AS view_name, COUNT(*) AS row_count FROM project_reporting.vw_dim_month
UNION ALL SELECT 'vw_market_daily',          COUNT(*) FROM project_reporting.vw_market_daily
UNION ALL SELECT 'vw_monthly_market',        COUNT(*) FROM project_reporting.vw_monthly_market
UNION ALL SELECT 'vw_sector_risk',           COUNT(*) FROM project_reporting.vw_sector_risk
UNION ALL SELECT 'vw_stock_performance',     COUNT(*) FROM project_reporting.vw_stock_performance
UNION ALL SELECT 'vw_policy_impact',         COUNT(*) FROM project_reporting.vw_policy_impact
UNION ALL SELECT 'vw_sector_policy_window',  COUNT(*) FROM project_reporting.vw_sector_policy_window
UNION ALL SELECT 'vw_sector_rate_sensitivity', COUNT(*) FROM project_reporting.vw_sector_rate_sensitivity
UNION ALL SELECT 'vw_market_events_monthly', COUNT(*) FROM project_reporting.vw_market_events_monthly;
