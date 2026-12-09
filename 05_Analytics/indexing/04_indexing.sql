-- =====================================================================================
-- PSX Market Risk Data Warehouse - Phase 3
-- 04_indexing.sql : query optimisation  -  EXPLAIN ANALYZE before / CREATE INDEX / after
--
-- Four workload queries that the dashboard and the analytics run often. Each one is
-- measured without the Phase 3 index, then the index is created and it is measured again.
-- Compare "Execution Time" (actual ms) and the top-line "cost=..." (planner estimate).
--
-- How to run in pgAdmin: run STEP 0, then each EXPLAIN on its own (select + F5),
-- copy the plan text, then STEP 2, then each EXPLAIN again.
-- (Indexes already in place from Phase 2: the primary keys and ux_dim_stock_current.)
-- =====================================================================================


-- =====================================================================================
-- STEP 0. Clean start: remove the Phase 3 indexes (if a previous run created them)
--         and refresh planner statistics.
-- =====================================================================================
DROP INDEX IF EXISTS project_dw.ix_fdsp_stock_date;
DROP INDEX IF EXISTS project_dw.ix_dim_stock_symbol;
DROP INDEX IF EXISTS project_dw.ix_fdsp_tier_date;
DROP INDEX IF EXISTS project_dw.ix_fme_type_stock;
DROP INDEX IF EXISTS project_dw.ix_fsd_sector_date;

ANALYZE project_dw.fact_daily_stock_price;
ANALYZE project_dw.fact_market_event;
ANALYZE project_dw.fact_sector_daily;
ANALYZE project_dw.dim_stock;


-- =====================================================================================
-- STEP 1. BEFORE indexing
-- =====================================================================================

-- B1. Full price history of one stock (stock drill-down page; all SCD2 versions)
EXPLAIN (ANALYZE, BUFFERS)
SELECT d.full_date, f.close_price, f.volume, f.volatility_20d
FROM project_dw.fact_daily_stock_price f
JOIN project_dw.dim_stock s ON s.stock_key = f.stock_key
JOIN project_dw.dim_date  d ON d.date_key  = f.date_key
WHERE s.symbol = 'OGDC'
ORDER BY d.full_date;

-- B2. High-tier stock-days per stock in one year (Q4). risk_tier_key 3 = High (static key)
EXPLAIN (ANALYZE, BUFFERS)
SELECT f.stock_key, COUNT(*) AS high_days, AVG(f.volatility_20d) AS avg_vol
FROM project_dw.fact_daily_stock_price f
WHERE f.risk_tier_key = 3
  AND f.date_key BETWEEN 20250101 AND 20251231
GROUP BY f.stock_key;

-- B3. Limit-down events per stock (Q14). event_type_key 3 = LIMIT_DOWN (static key)
EXPLAIN (ANALYZE, BUFFERS)
SELECT e.stock_key, COUNT(*) AS limit_down_events
FROM project_dw.fact_market_event e
WHERE e.event_type_key = 3
GROUP BY e.stock_key;

-- B4. Daily time series of one sector (sector trend visual)
EXPLAIN (ANALYZE, BUFFERS)
SELECT f.date_key, f.avg_volatility_20d, f.sector_volume
FROM project_dw.fact_sector_daily f
WHERE f.sector_key = (SELECT sector_key FROM project_dw.dim_sector WHERE sector_name = 'Commercial Banks')
ORDER BY f.date_key;


-- =====================================================================================
-- STEP 2. Create B-tree indexes
--   The primary keys lead with date_key, so they cannot serve filters on stock, tier,
--   event type or sector alone. Each index puts the filter column first.
-- =====================================================================================
-- B1: stock first, date second -> one index range scan per stock, already in date order
CREATE INDEX ix_fdsp_stock_date  ON project_dw.fact_daily_stock_price (stock_key, date_key);
-- B1: symbol lookup over all SCD2 versions (ux_dim_stock_current only covers current rows)
CREATE INDEX ix_dim_stock_symbol ON project_dw.dim_stock (symbol);
-- B2: equality on tier + range on date; INCLUDE makes it a covering (index-only) scan
CREATE INDEX ix_fdsp_tier_date   ON project_dw.fact_daily_stock_price (risk_tier_key, date_key) INCLUDE (stock_key, volatility_20d);
-- B3: equality on event type, grouped by stock -> covering index
CREATE INDEX ix_fme_type_stock   ON project_dw.fact_market_event (event_type_key, stock_key);
-- B4: sector first, date second
CREATE INDEX ix_fsd_sector_date  ON project_dw.fact_sector_daily (sector_key, date_key);

-- VACUUM updates the visibility map so index-only scans can skip the table
-- (run it on its own line in pgAdmin; it cannot run inside a transaction block)
VACUUM ANALYZE project_dw.fact_daily_stock_price;
VACUUM ANALYZE project_dw.fact_market_event;
VACUUM ANALYZE project_dw.fact_sector_daily;
VACUUM ANALYZE project_dw.dim_stock;


-- =====================================================================================
-- STEP 3. AFTER indexing (same four queries)
-- =====================================================================================

-- A1
EXPLAIN (ANALYZE, BUFFERS)
SELECT d.full_date, f.close_price, f.volume, f.volatility_20d
FROM project_dw.fact_daily_stock_price f
JOIN project_dw.dim_stock s ON s.stock_key = f.stock_key
JOIN project_dw.dim_date  d ON d.date_key  = f.date_key
WHERE s.symbol = 'OGDC'
ORDER BY d.full_date;

-- A2
EXPLAIN (ANALYZE, BUFFERS)
SELECT f.stock_key, COUNT(*) AS high_days, AVG(f.volatility_20d) AS avg_vol
FROM project_dw.fact_daily_stock_price f
WHERE f.risk_tier_key = 3
  AND f.date_key BETWEEN 20250101 AND 20251231
GROUP BY f.stock_key;

-- A3
EXPLAIN (ANALYZE, BUFFERS)
SELECT e.stock_key, COUNT(*) AS limit_down_events
FROM project_dw.fact_market_event e
WHERE e.event_type_key = 3
GROUP BY e.stock_key;

-- A4
EXPLAIN (ANALYZE, BUFFERS)
SELECT f.date_key, f.avg_volatility_20d, f.sector_volume
FROM project_dw.fact_sector_daily f
WHERE f.sector_key = (SELECT sector_key FROM project_dw.dim_sector WHERE sector_name = 'Commercial Banks')
ORDER BY f.date_key;


-- =====================================================================================
-- STEP 4. Index inventory and size (storage cost of the optimisation)
-- =====================================================================================
SELECT i.schemaname, i.tablename, i.indexname,
       pg_size_pretty(pg_relation_size((i.schemaname || '.' || i.indexname)::regclass)) AS index_size,
       i.indexdef
FROM pg_indexes i
WHERE i.schemaname = 'project_dw'
ORDER BY i.tablename, i.indexname;
