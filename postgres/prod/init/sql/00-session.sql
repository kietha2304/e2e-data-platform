-- Settings for every seed session. 02-seed.sh runs this file first in each one.
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET synchronous_commit = off;
SET work_mem = '96MB';
SET maintenance_work_mem = '256MB';
SET max_parallel_maintenance_workers = 4;
-- random() is seeded per process, so one process must draw every number of a
-- statement for the seed to be repeatable.
SET max_parallel_workers_per_gather = 0;
SELECT SETSEED(0.42) \g /dev/null
