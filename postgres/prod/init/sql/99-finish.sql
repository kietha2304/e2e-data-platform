-- Last step: identity counters, the updated_at triggers, and clearing up.

-- The seed wrote its own ids, so move each counter past them.
SELECT SETVAL(PG_GET_SERIAL_SEQUENCE(c.table_name, c.column_name),
              GREATEST(1, (XPATH('/row/max/text()',
                QUERY_TO_XML(FORMAT('SELECT max(%I) FROM %I', c.column_name, c.table_name), TRUE, TRUE, '')))[1]::TEXT::BIGINT))
FROM information_schema.columns AS c
WHERE c.table_schema = 'public' AND c.is_identity = 'YES' \g /dev/null

-- From here on the application changes rows, and updated_at has to follow.
-- Batch ingestion finds changed rows by this column.
CREATE FUNCTION set_updated_at() RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

SELECT FORMAT('CREATE TRIGGER %I BEFORE UPDATE ON %I FOR EACH ROW EXECUTE FUNCTION set_updated_at()',
              c.table_name || '_set_updated_at', c.table_name)
FROM information_schema.columns AS c
WHERE c.table_schema = 'public' AND c.column_name = 'updated_at'
ORDER BY c.table_name \gexec

-- The size the database was seeded at, for checks.sql to compare row counts with.
ALTER DATABASE :"DBNAME" SET marketplace.seed_scale = :'scale';

DROP SCHEMA seed CASCADE;
