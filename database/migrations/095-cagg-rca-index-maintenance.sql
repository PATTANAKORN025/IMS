-- 095: Restore real-time CAGG behavior, reduce RCA refresh load, and
-- clean up redundant index/compression-policy state.
--
-- Context:
--   094 recreated ldi_data_hourly without `materialized_only=false`, which
--   regressed the setting established by 065. Restore real-time aggregation.
--   083 intentionally removed the ldi_alarm_log compression policy because
--   the FK from ldi_alarm_lifecycle blocks compress_chunk truncation; keep
--   that policy absent explicitly.
--   1037 refreshes the SPC/RCA materialized views every minute (~4s each).
--   The alert group evaluates every 5 minutes; refreshing at the same cadence
--   cuts the constant DB load without changing alert freshness.
--   ldi_alarm_log_logdate_idx (logdate DESC) duplicates the leading column of
--   the primary key (logdate, logid), which can already serve time-range and
--   reverse-order scans.

BEGIN;

ALTER MATERIALIZED VIEW IF EXISTS public.ldi_data_hourly
  SET (timescaledb.materialized_only = false);

SELECT remove_compression_policy('public.ldi_alarm_log', if_exists => true);

DO $$
DECLARE
  rca_job_id INTEGER;
BEGIN
  SELECT job_id
    INTO rca_job_id
    FROM timescaledb_information.jobs
   WHERE proc_name = 'refresh_spc_fleet_rca_mvs'
   ORDER BY job_id
   LIMIT 1;

  IF rca_job_id IS NOT NULL THEN
    PERFORM alter_job(rca_job_id, schedule_interval => INTERVAL '5 minutes');
  END IF;
END
$$;

DROP INDEX IF EXISTS public.ldi_alarm_log_logdate_idx;

COMMIT;
