-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN unique_key TEXT;
CREATE UNIQUE INDEX slate_jobs_unique ON slate_jobs (job_name, unique_key)
  WHERE unique_key IS NOT NULL AND status IN ('scheduled', 'ready', 'running');

CREATE TABLE slate_recurring_tasks (
  name TEXT PRIMARY KEY,
  last_run_at DATETIME NOT NULL,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);

-- migrate:down
DROP TABLE slate_recurring_tasks;
DROP INDEX slate_jobs_unique;
ALTER TABLE slate_jobs DROP COLUMN unique_key;
