-- Settings for every seed session. 02-seed.sh runs this file first in each one.
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET synchronous_commit = off;
-- The container has 2 GB and up to eight sessions sort and hash at once.
SET work_mem = '48MB';
SET maintenance_work_mem = '128MB';
SET max_parallel_maintenance_workers = 2;
-- Compiling the seed's long expressions takes longer than running them.
SET jit = off;
-- random() is seeded per process, so one process must draw every number of a
-- statement for the seed to be repeatable.
SET max_parallel_workers_per_gather = 0;
-- Times are computed in UTC whatever the server's setting. Durations are
-- written in hours, never in days: adding an interval with a days part to a
-- timestamp goes through the calendar and is several times slower.
SET TimeZone = 'UTC';
SELECT SETSEED(0.42) \g /dev/null
