-- =====================================================================================
-- PSX Market Risk Data Warehouse - Phase 3
-- 02_analytics.sql : Analytical SQL answering all 14 Business Questions
-- Author : Hassan Shakil (24L-2521)
-- Run after: 01_Views.sql (reads from project_reporting views and project_dw tables)
-- SQL features: Aggregates (SUM/AVG/COUNT/FILTER), LAG, RANK, DENSE_RANK, NTILE,
--               and running totals (ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW).
-- Note: Unknown members (key -1) are excluded from analytical reporting.
-- =====================================================================================


-- =====================================================================================
-- THEME 1: RISK & VOLATILITY (Q1 - Q4)
-- =====================================================================================

-- -------------------------------------------------------------------------------------
-- Q1. Which stocks are currently in the High volatility tier, and how volatile are they?
-- Techniques: Filtering reporting view, RANK(), comparison to market average
-- -------------------------------------------------------------------------------------
SELECT RANK() OVER (ORDER BY last_volatility_20d DESC) AS volatility_rank,
       symbol,
       company_name,
       sector_name,
       sector_group,
       last_date,
       last_close,
       ROUND((last_volatility_20d * 100)::NUMERIC, 2)  AS last_vol_20d_pct,
       ROUND((last_risk_percentile * 100)::NUMERIC, 1) AS risk_percentile_pct,
       ROUND((pct_days_high_risk * 100)::NUMERIC, 1)   AS lifetime_high_risk_pct,
       total_volume,
       ROUND((last_volatility_20d - AVG(last_volatility_20d) OVER ())::NUMERIC * 100, 2) AS spread_vs_high_tier_avg_pp
FROM project_reporting.vw_stock_performance
WHERE is_active = TRUE
  AND last_risk_tier = 'High'
ORDER BY volatility_rank
LIMIT 25;


-- -------------------------------------------------------------------------------------
-- Q2. Which sectors have the highest average 20-day volatility each month?
-- Techniques: Partitioned RANK(), conditional counts (how often #1), aggregations
-- -------------------------------------------------------------------------------------
-- 2A. Monthly #1 most volatile sector (most recent 24 months)
SELECT year_month,
       sector_name,
       sector_group,
       avg_stocks_traded,
       ROUND((avg_volatility_20d * 100)::NUMERIC, 2) AS avg_vol_20d_pct,
       ROUND((avg_pct_high_risk * 100)::NUMERIC, 1)  AS pct_high_risk,
       ROUND((sector_return * 100)::NUMERIC, 2)      AS monthly_return_pct
FROM project_reporting.vw_sector_risk
WHERE volatility_rank_in_month = 1
  AND sector_group <> 'Legacy'
ORDER BY year_month DESC
LIMIT 24;

-- 2B. Sector consistency: which sectors ranked #1 or Top-3 most often (2015-2026)
SELECT sector_name,
       sector_group,
       COUNT(*)                                              AS months_observed,
       COUNT(*) FILTER (WHERE volatility_rank_in_month = 1)  AS months_ranked_1st,
       COUNT(*) FILTER (WHERE volatility_rank_in_month <= 3) AS months_in_top_3,
       ROUND((AVG(avg_volatility_20d) * 100)::NUMERIC, 2)    AS overall_avg_vol_pct,
       ROUND((AVG(avg_pct_high_risk) * 100)::NUMERIC, 1)     AS overall_high_tier_share_pct,
       RANK() OVER (ORDER BY AVG(avg_volatility_20d) DESC)   AS overall_risk_rank
FROM project_reporting.vw_sector_risk
WHERE sector_group <> 'Legacy'
GROUP BY sector_name, sector_group
ORDER BY overall_risk_rank;


-- -------------------------------------------------------------------------------------
-- Q3. How has market volatility trended by month and year from 2015 to 2026?
-- Techniques: LAG() for YoY/MoM changes, running total volume, compounded annual return
-- -------------------------------------------------------------------------------------
-- 3A. Yearly market trend (2015-2026) with YoY LAG and cumulative volume
WITH yearly AS (
    SELECT d.year,
           COUNT(*)                                       AS trading_days,
           SUM(f.total_volume)                            AS annual_volume,
           EXP(SUM(f.market_return)) - 1                  AS annual_return,
           AVG(f.market_volatility_20d)                   AS avg_market_vol_20d,
           MAX(f.market_volatility_20d)                   AS peak_market_vol_20d,
           AVG(f.pct_stocks_high_risk)                    AS avg_pct_high_risk
    FROM project_dw.fact_market_daily f
    JOIN project_dw.dim_date d ON d.date_key = f.date_key
    WHERE f.date_key > 0
    GROUP BY d.year
)
SELECT year,
       trading_days,
       annual_volume,
       SUM(annual_volume) OVER (ORDER BY year ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total_volume,
       ROUND((annual_return * 100)::NUMERIC, 2)                                                 AS annual_return_pct,
       ROUND((avg_market_vol_20d * 100)::NUMERIC, 2)                                            AS avg_vol_20d_pct,
       ROUND(((avg_market_vol_20d - LAG(avg_market_vol_20d) OVER (ORDER BY year)) * 100)::NUMERIC, 2) AS yoy_vol_change_pp,
       ROUND((peak_market_vol_20d * 100)::NUMERIC, 2)                                           AS peak_vol_20d_pct,
       ROUND((avg_pct_high_risk * 100)::NUMERIC, 1)                                             AS avg_high_risk_share_pct
FROM yearly
ORDER BY year;

-- 3B. Top 12 highest-volatility months in PSX history (with running volume)
SELECT year_month,
       trading_days,
       ROUND((avg_market_vol_20d * 100)::NUMERIC, 2) AS avg_vol_20d_pct,
       ROUND((max_market_volatility_20d * 100)::NUMERIC, 2) AS peak_vol_20d_pct,
       ROUND((volatility_change * 100)::NUMERIC, 2)         AS mom_vol_change_pp,
       ROUND((market_return * 100)::NUMERIC, 2)             AS monthly_return_pct,
       policy_rate_pct,
       RANK() OVER (ORDER BY avg_market_volatility_20d DESC) AS vol_rank
FROM project_reporting.vw_monthly_market
WHERE avg_market_volatility_20d IS NOT NULL
ORDER BY vol_rank
LIMIT 12;


-- -------------------------------------------------------------------------------------
-- Q4. Which stocks spent the most trading days in the High risk tier in a given year?
-- Techniques: Partitioned RANK() per year, cumulative High-risk days running total
-- -------------------------------------------------------------------------------------
WITH stock_yearly_risk AS (
    SELECT d.year,
           s.symbol,
           MAX(s.company_name)                                   AS company_name,
           sec.sector_name,
           COUNT(*)                                              AS trading_days,
           COUNT(*) FILTER (WHERE rt.tier_name = 'High')         AS high_risk_days,
           AVG(f.volatility_20d) FILTER (WHERE rt.tier_name = 'High') AS avg_vol_when_high
    FROM project_dw.fact_daily_stock_price f
    JOIN project_dw.dim_date      d   ON d.date_key      = f.date_key
    JOIN project_dw.dim_stock     s   ON s.stock_key     = f.stock_key
    JOIN project_dw.dim_sector    sec ON sec.sector_key  = s.sector_key
    JOIN project_dw.dim_risk_tier rt  ON rt.risk_tier_key = f.risk_tier_key
    WHERE f.date_key > 0
      AND f.stock_key > 0
    GROUP BY d.year, s.symbol, sec.sector_name
),
ranked AS (
    SELECT year,
           symbol,
           company_name,
           sector_name,
           trading_days,
           high_risk_days,
           ROUND((high_risk_days::DOUBLE PRECISION / NULLIF(trading_days, 0) * 100)::NUMERIC, 1) AS pct_year_high_risk,
           ROUND((avg_vol_when_high * 100)::NUMERIC, 2)                                           AS avg_vol_when_high_pct,
           SUM(high_risk_days) OVER (PARTITION BY symbol ORDER BY year ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cumulative_high_days,
           RANK() OVER (PARTITION BY year ORDER BY high_risk_days DESC, avg_vol_when_high DESC)  AS year_rank
    FROM stock_yearly_risk
    WHERE high_risk_days > 0
)
SELECT year,
       year_rank,
       symbol,
       company_name,
       sector_name,
       high_risk_days,
       trading_days,
       pct_year_high_risk,
       avg_vol_when_high_pct,
       cumulative_high_days
FROM ranked
WHERE year >= 2023
  AND year_rank <= 5
ORDER BY year DESC, year_rank;


-- =====================================================================================
-- THEME 2: SYSTEMIC VS IDIOSYNCRATIC RISK (Q5 - Q7)
-- =====================================================================================

-- -------------------------------------------------------------------------------------
-- Q5. On which days and months was turbulence market-wide (high share of High-tier stocks)?
-- Techniques: RANK(), NTILE(4) stress regimes, threshold filtering
-- -------------------------------------------------------------------------------------
-- 5A. Top 15 systemic-stress trading days (highest pct_stocks_high_risk)
SELECT full_date,
       year_month,
       stocks_traded,
       advancers,
       decliners,
       ROUND((market_return * 100)::NUMERIC, 2)         AS market_return_pct,
       ROUND((market_volatility_20d * 100)::NUMERIC, 2) AS market_vol_20d_pct,
       ROUND((pct_stocks_high_risk * 100)::NUMERIC, 1)  AS pct_stocks_high_risk,
       policy_rate_pct,
       RANK() OVER (ORDER BY pct_stocks_high_risk DESC) AS systemic_stress_rank
FROM project_reporting.vw_market_daily
WHERE pct_stocks_high_risk IS NOT NULL
ORDER BY systemic_stress_rank
LIMIT 15;

-- 5B. Top 15 systemic-stress months
SELECT year_month,
       trading_days,
       ROUND((avg_pct_stocks_high_risk * 100)::NUMERIC, 1)  AS avg_pct_high_risk,
       ROUND((avg_market_volatility_20d * 100)::NUMERIC, 2) AS avg_market_vol_20d_pct,
       ROUND((market_return * 100)::NUMERIC, 2)             AS monthly_return_pct,
       ROUND(advance_decline_ratio::NUMERIC, 2)             AS adv_dec_ratio,
       policy_rate_pct
FROM project_reporting.vw_monthly_market
WHERE avg_pct_stocks_high_risk IS NOT NULL
ORDER BY avg_pct_stocks_high_risk DESC
LIMIT 15;


-- -------------------------------------------------------------------------------------
-- Q6. Which stocks were highly volatile while the overall market was calm (idiosyncratic risk)?
-- Techniques: Cross-fact comparison (stock vs market), excess volatility, RANK()
-- Calm market = trading days where pct_stocks_high_risk < 15% and market_vol_20d < 15%
-- -------------------------------------------------------------------------------------
WITH calm_market_idiosyncratic AS (
    SELECT s.symbol,
           MAX(s.company_name)                             AS company_name,
           sec.sector_name,
           COUNT(*)                                        AS high_risk_days_in_calm_mkt,
           AVG(f.volatility_20d)                           AS avg_stock_vol_20d,
           AVG(m.market_volatility_20d)                    AS avg_mkt_vol_20d,
           AVG(f.volatility_20d - m.market_volatility_20d) AS avg_excess_vol
    FROM project_dw.fact_daily_stock_price f
    JOIN project_dw.fact_market_daily      m   ON m.date_key      = f.date_key
    JOIN project_dw.dim_stock              s   ON s.stock_key     = f.stock_key
    JOIN project_dw.dim_sector             sec ON sec.sector_key  = s.sector_key
    JOIN project_dw.dim_risk_tier          rt  ON rt.risk_tier_key = f.risk_tier_key
    WHERE f.date_key > 0
      AND f.stock_key > 0
      AND rt.tier_name = 'High'
      AND m.pct_stocks_high_risk < 0.15
      AND m.market_volatility_20d < 0.15
    GROUP BY s.symbol, sec.sector_name
    HAVING COUNT(*) >= 30
)
SELECT RANK() OVER (ORDER BY high_risk_days_in_calm_mkt DESC, avg_excess_vol DESC) AS idiosyncratic_rank,
       symbol,
       company_name,
       sector_name,
       high_risk_days_in_calm_mkt,
       ROUND((avg_stock_vol_20d * 100)::NUMERIC, 2) AS avg_stock_vol_pct,
       ROUND((avg_mkt_vol_20d * 100)::NUMERIC, 2)   AS avg_calm_mkt_vol_pct,
       ROUND((avg_excess_vol * 100)::NUMERIC, 2)    AS excess_idiosyncratic_vol_pp
FROM calm_market_idiosyncratic
ORDER BY idiosyncratic_rank
LIMIT 20;


-- -------------------------------------------------------------------------------------
-- Q7. How does market breadth (advancers vs decliners) change during high-volatility periods?
-- Techniques: NTILE(4) volatility quartiles, LAG() across regimes, aggregate breadth stats
-- -------------------------------------------------------------------------------------
WITH vol_quartiles AS (
    SELECT full_date,
           advancers,
           decliners,
           advance_decline_ratio,
           market_return,
           market_volatility_20d,
           pct_stocks_high_risk,
           NTILE(4) OVER (ORDER BY market_volatility_20d) AS vol_quartile
    FROM project_reporting.vw_market_daily
    WHERE market_volatility_20d IS NOT NULL
),
regime_stats AS (
    SELECT vol_quartile,
           CASE vol_quartile
               WHEN 1 THEN 'Q1 - Calm (Lowest 25%)'
               WHEN 2 THEN 'Q2 - Normal'
               WHEN 3 THEN 'Q3 - Elevated'
               WHEN 4 THEN 'Q4 - High Stress (Top 25%)'
           END AS volatility_regime,
           COUNT(*)                                           AS trading_days,
           MIN(market_volatility_20d)                         AS min_vol,
           MAX(market_volatility_20d)                         AS max_vol,
           AVG(advancers)                                     AS avg_advancers,
           AVG(decliners)                                     AS avg_decliners,
           SUM(advancers)::DOUBLE PRECISION / NULLIF(SUM(decliners), 0) AS net_adv_dec_ratio,
           AVG(pct_stocks_high_risk)                          AS avg_pct_high_risk,
           AVG(market_return)                                 AS avg_daily_return
    FROM vol_quartiles
    GROUP BY vol_quartile
)
SELECT vol_quartile,
       volatility_regime,
       trading_days,
       ROUND((min_vol * 100)::NUMERIC, 2)           AS min_vol_pct,
       ROUND((max_vol * 100)::NUMERIC, 2)           AS max_vol_pct,
       ROUND(avg_advancers::NUMERIC, 1)             AS avg_advancers,
       ROUND(avg_decliners::NUMERIC, 1)             AS avg_decliners,
       ROUND(net_adv_dec_ratio::NUMERIC, 3)         AS net_adv_dec_ratio,
       ROUND((net_adv_dec_ratio - LAG(net_adv_dec_ratio) OVER (ORDER BY vol_quartile))::NUMERIC, 3) AS breadth_shift_vs_prev_regime,
       ROUND((avg_pct_high_risk * 100)::NUMERIC, 1) AS avg_high_risk_share_pct,
       ROUND((avg_daily_return * 100)::NUMERIC, 3)  AS avg_daily_return_pct
FROM regime_stats
ORDER BY vol_quartile;


-- =====================================================================================
-- THEME 3: MONETARY POLICY TRANSMISSION (Q8 - Q10)
-- =====================================================================================

-- -------------------------------------------------------------------------------------
-- Q8. How does market volatility change in the 10 trading days before and after an SBP decision?
-- Techniques: Event-window comparison (vw_policy_impact), RANK(), running decision count
-- -------------------------------------------------------------------------------------
SELECT ROW_NUMBER() OVER (ORDER BY decision_date) AS decision_seq,
       decision_date,
       action_name,
       previous_rate_pct,
       policy_rate_pct,
       change_bps,
       ROUND((vol20_before * 100)::NUMERIC, 2)        AS vol20_before_pct,
       ROUND((vol20_after * 100)::NUMERIC, 2)         AS vol20_after_pct,
       ROUND((vol20_change * 100)::NUMERIC, 2)        AS vol20_change_pp,
       ROUND((realized_vol_before * 100)::NUMERIC, 2) AS realized_vol_before_pct,
       ROUND((realized_vol_after * 100)::NUMERIC, 2)  AS realized_vol_after_pct,
       ROUND((realized_vol_change * 100)::NUMERIC, 2) AS realized_vol_change_pp,
       ROUND((return_10d_before * 100)::NUMERIC, 2)   AS return_10d_before_pct,
       ROUND((return_10d_after * 100)::NUMERIC, 2)    AS return_10d_after_pct,
       RANK() OVER (ORDER BY vol20_change DESC)       AS vol_spike_rank
FROM project_reporting.vw_policy_impact
ORDER BY decision_date DESC;


-- -------------------------------------------------------------------------------------
-- Q9. Do rate hikes and rate cuts affect market returns and volatility differently?
-- Techniques: Conditional aggregates by policy action (Hike / Cut / Hold)
-- -------------------------------------------------------------------------------------
SELECT action_name,
       COUNT(*)                                                AS decisions,
       ROUND(AVG(change_bps)::NUMERIC, 1)                      AS avg_change_bps,
       ROUND((AVG(return_10d_before) * 100)::NUMERIC, 2)       AS avg_10d_ret_before_pct,
       ROUND((AVG(return_10d_after) * 100)::NUMERIC, 2)        AS avg_10d_ret_after_pct,
       ROUND(((AVG(return_10d_after) - AVG(return_10d_before)) * 100)::NUMERIC, 2) AS return_swing_pp,
       ROUND((AVG(vol20_before) * 100)::NUMERIC, 2)            AS avg_vol20_before_pct,
       ROUND((AVG(vol20_after) * 100)::NUMERIC, 2)             AS avg_vol20_after_pct,
       ROUND((AVG(vol20_change) * 100)::NUMERIC, 2)            AS avg_vol20_change_pp,
       ROUND((AVG(realized_vol_change) * 100)::NUMERIC, 2)     AS avg_realized_vol_change_pp,
       COUNT(*) FILTER (WHERE vol20_change > 0)                AS decisions_where_vol_rose,
       ROUND(AVG(adv_dec_ratio_after)::NUMERIC, 2)             AS avg_adv_dec_after
FROM project_reporting.vw_policy_impact
GROUP BY action_name
ORDER BY decisions DESC;


-- -------------------------------------------------------------------------------------
-- Q10. Which sectors are most sensitive to policy rate changes (e.g. banks vs cement)?
-- Techniques: RANK() over excess returns (cut_minus_hike), rate-profile classification
-- -------------------------------------------------------------------------------------
SELECT RANK() OVER (ORDER BY cut_minus_hike DESC)            AS cut_winner_rank,
       sector_name,
       sector_group,
       hike_windows,
       cut_windows,
       ROUND((avg_return_after_hike * 100)::NUMERIC, 2)      AS avg_10d_ret_hike_pct,
       ROUND((avg_return_after_cut * 100)::NUMERIC, 2)       AS avg_10d_ret_cut_pct,
       ROUND((excess_after_hike * 100)::NUMERIC, 2)          AS excess_vs_mkt_hike_pp,
       ROUND((excess_after_cut * 100)::NUMERIC, 2)           AS excess_vs_mkt_cut_pp,
       ROUND((cut_minus_hike * 100)::NUMERIC, 2)             AS cut_minus_hike_pp,
       rate_profile
FROM project_reporting.vw_sector_rate_sensitivity
ORDER BY cut_winner_rank;


-- =====================================================================================
-- THEME 4: LIQUIDITY & TRADING ACTIVITY (Q11 - Q12)
-- =====================================================================================

-- -------------------------------------------------------------------------------------
-- Q11. Which stocks and sectors trade the most volume, and is low liquidity linked to higher risk?
-- Techniques: RANK() for top stocks/sectors + NTILE(4) liquidity quartiles vs volatility
-- -------------------------------------------------------------------------------------
-- 11A. Top 15 most heavily traded stocks (with share of total volume & running share)
WITH top_stocks AS (
    SELECT symbol,
           company_name,
           sector_name,
           total_volume,
           avg_volume_when_traded,
           ROUND((avg_volatility_20d * 100)::NUMERIC, 2)  AS avg_vol_20d_pct,
           ROUND((pct_days_high_risk * 100)::NUMERIC, 1)  AS pct_days_high_risk,
           last_risk_tier,
           total_volume::DOUBLE PRECISION / NULLIF(SUM(total_volume) OVER (), 0) AS share_of_total_vol
    FROM project_reporting.vw_stock_performance
)
SELECT RANK() OVER (ORDER BY total_volume DESC) AS volume_rank,
       symbol,
       company_name,
       sector_name,
       total_volume,
       avg_volume_when_traded,
       ROUND((share_of_total_vol * 100)::NUMERIC, 2) AS pct_of_market_vol,
       ROUND((SUM(share_of_total_vol) OVER (ORDER BY total_volume DESC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) * 100)::NUMERIC, 2) AS cumulative_vol_pct,
       avg_vol_20d_pct,
       pct_days_high_risk,
       last_risk_tier
FROM top_stocks
ORDER BY volume_rank
LIMIT 15;

-- 11B. Top 10 sectors by total volume
SELECT RANK() OVER (ORDER BY SUM(sector_volume) DESC) AS sector_vol_rank,
       sector_name,
       sector_group,
       SUM(sector_volume)                             AS total_sector_volume,
       ROUND((SUM(sector_volume)::DOUBLE PRECISION / NULLIF(SUM(SUM(sector_volume)) OVER (), 0) * 100)::NUMERIC, 2) AS vol_share_pct,
       ROUND((AVG(avg_volatility_20d) * 100)::NUMERIC, 2) AS avg_vol_20d_pct
FROM project_reporting.vw_sector_risk
WHERE sector_group <> 'Legacy'
GROUP BY sector_name, sector_group
ORDER BY sector_vol_rank
LIMIT 10;

-- 11C. Liquidity vs Risk test: NTILE(4) buckets by avg daily volume
WITH liquidity_buckets AS (
    SELECT symbol,
           avg_volume_when_traded,
           avg_volatility_20d,
           pct_days_high_risk,
           pct_days_traded,
           NTILE(4) OVER (ORDER BY avg_volume_when_traded) AS liquidity_quartile
    FROM project_reporting.vw_stock_performance
    WHERE days_rated >= 20
      AND avg_volume_when_traded > 0
)
SELECT liquidity_quartile,
       CASE liquidity_quartile
           WHEN 1 THEN 'Q1 - Lowest Liquidity (Bottom 25%)'
           WHEN 2 THEN 'Q2 - Below Median'
           WHEN 3 THEN 'Q3 - Above Median'
           WHEN 4 THEN 'Q4 - Highest Liquidity (Top 25%)'
       END AS liquidity_tier,
       COUNT(*)                                       AS stock_count,
       ROUND(AVG(avg_volume_when_traded))             AS avg_daily_shares,
       ROUND((AVG(pct_days_traded) * 100)::NUMERIC, 1) AS avg_pct_days_traded,
       ROUND((AVG(avg_volatility_20d) * 100)::NUMERIC, 2) AS avg_volatility_20d_pct,
       ROUND((AVG(pct_days_high_risk) * 100)::NUMERIC, 1) AS avg_pct_high_risk_days
FROM liquidity_buckets
GROUP BY liquidity_quartile
ORDER BY liquidity_quartile;


-- -------------------------------------------------------------------------------------
-- Q12. How many stocks were listed and actively traded each year, and which stocks were delisted?
-- Techniques: Yearly aggregates + LAG() YoY changes + inactive/delisted identification
-- -------------------------------------------------------------------------------------
-- 12A. Yearly listed vs actively traded stocks
WITH yearly_listings AS (
    SELECT year,
           ROUND(AVG(stocks_listed)) AS avg_stocks_listed,
           ROUND(AVG(stocks_traded)) AS avg_stocks_traded,
           MAX(stocks_listed)        AS max_stocks_listed,
           COUNT(*)                  AS trading_days
    FROM project_reporting.vw_market_daily
    GROUP BY year
)
SELECT year,
       trading_days,
       avg_stocks_listed,
       avg_stocks_traded,
       ROUND((avg_stocks_traded::DOUBLE PRECISION / NULLIF(avg_stocks_listed, 0) * 100)::NUMERIC, 1) AS active_trading_ratio_pct,
       avg_stocks_listed - LAG(avg_stocks_listed) OVER (ORDER BY year) AS yoy_listed_change,
       max_stocks_listed
FROM yearly_listings
ORDER BY year;

-- 12B. Inactive / delisted / suspended stocks (is_active = FALSE, ordered by most recently inactive)
SELECT symbol,
       company_name,
       sector_name,
       sector_group,
       first_trade_date,
       last_trade_date,
       days_listed,
       days_traded,
       total_volume
FROM project_reporting.vw_stock_performance
WHERE is_active = FALSE
ORDER BY last_trade_date DESC, days_listed DESC
LIMIT 25;


-- =====================================================================================
-- THEME 5: MARKET EVENTS & TAIL RISK (Q13 - Q14)
-- =====================================================================================

-- -------------------------------------------------------------------------------------
-- Q13. Which stocks had corporate action adjustments (bonus, split, rights) and how often?
-- Techniques: Aggregates, RANK(), and yearly running total of adjustments
-- -------------------------------------------------------------------------------------
-- 13A. Top 20 stocks by corporate action price adjustments (PRICE_ADJ)
SELECT RANK() OVER (ORDER BY price_adj_events DESC) AS adj_rank,
       symbol,
       company_name,
       sector_name,
       price_adj_events,
       days_listed,
       ROUND((price_adj_events::DOUBLE PRECISION / NULLIF(days_listed, 0) * 252)::NUMERIC, 2) AS avg_adjustments_per_year
FROM project_reporting.vw_stock_performance
WHERE price_adj_events > 0
ORDER BY adj_rank
LIMIT 20;

-- 13B. Corporate action adjustments by year (with cumulative running total)
SELECT year,
       SUM(events)          AS annual_price_adj_events,
       SUM(SUM(events)) OVER (ORDER BY year ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cumulative_adj_events,
       MAX(stocks_affected) AS peak_stocks_in_a_month
FROM project_reporting.vw_market_events_monthly
WHERE event_type_code = 'PRICE_ADJ'
GROUP BY year
ORDER BY year;


-- -------------------------------------------------------------------------------------
-- Q14. Which stocks hit price-limit moves most often, and in which periods?
-- Techniques: RANK(), LAG(), running totals across months/years
-- -------------------------------------------------------------------------------------
-- 14A. Top 20 stocks by total price-limit moves (LIMIT_UP + LIMIT_DOWN)
SELECT RANK() OVER (ORDER BY (limit_up_events + limit_down_events) DESC) AS limit_move_rank,
       symbol,
       company_name,
       sector_name,
       limit_up_events,
       limit_down_events,
       (limit_up_events + limit_down_events)                             AS total_limit_moves,
       ROUND(((limit_up_events + limit_down_events)::DOUBLE PRECISION / NULLIF(days_traded, 0) * 100)::NUMERIC, 2) AS pct_traded_days_at_limit,
       last_risk_tier
FROM project_reporting.vw_stock_performance
WHERE (limit_up_events + limit_down_events) > 0
ORDER BY limit_move_rank
LIMIT 20;

-- 14B. Peak months for LIMIT_DOWN and LIMIT_UP events (with MoM change and running total)
WITH monthly_limits AS (
    SELECT year,
           month,
           year_month,
           event_type_code,
           events,
           stocks_affected,
           LAG(events) OVER (PARTITION BY event_type_code ORDER BY year, month) AS prev_month_events,
           SUM(events) OVER (PARTITION BY event_type_code ORDER BY year, month ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total_events,
           RANK() OVER (PARTITION BY event_type_code ORDER BY events DESC) AS peak_month_rank
    FROM project_reporting.vw_market_events_monthly
    WHERE event_type_code IN ('LIMIT_UP', 'LIMIT_DOWN')
)
SELECT event_type_code,
       peak_month_rank,
       year_month,
       events,
       stocks_affected,
       prev_month_events,
       events - prev_month_events AS mom_change,
       running_total_events
FROM monthly_limits
WHERE peak_month_rank <= 10
ORDER BY event_type_code, peak_month_rank;
