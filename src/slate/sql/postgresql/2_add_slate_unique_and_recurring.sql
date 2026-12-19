-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN unique_key text;
COMMENT ON COLUMN slate_jobs.unique_key IS 'Unique key';
CREATE UNIQUE INDEX slate_jobs_unique ON slate_jobs (job_name, unique_key)
  WHERE unique_key IS NOT NULL AND status IN ('scheduled', 'ready', 'running');

CREATE TABLE slate_recurring_tasks (
  name text PRIMARY KEY,
  last_run_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
COMMENT ON TABLE slate_recurring_tasks IS 'Recurring tasks';
COMMENT ON COLUMN slate_recurring_tasks.name IS 'Recurring task name';
COMMENT ON COLUMN slate_recurring_tasks.last_run_at IS 'Last planned run';

-- migrate:down
DROP TABLE slate_recurring_tasks;
DROP INDEX slate_jobs_unique;
ALTER TABLE slate_jobs DROP COLUMN unique_key;
