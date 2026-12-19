-- migrate:up
ALTER TABLE slate_jobs
  ADD COLUMN unique_key VARCHAR(255) NULL COMMENT 'Unique key',
  ADD COLUMN active_unique_key VARCHAR(255) GENERATED ALWAYS AS (
    CASE WHEN status IN ('scheduled', 'ready', 'running') THEN unique_key END
  ) STORED COMMENT 'Unique key while unfinished',
  ADD UNIQUE KEY slate_jobs_unique (job_name, active_unique_key);

CREATE TABLE slate_recurring_tasks (
  name VARCHAR(255) NOT NULL PRIMARY KEY COMMENT 'Recurring task name',
  last_run_at DATETIME(6) NOT NULL COMMENT 'Last planned run',
  created_at DATETIME(6) NOT NULL,
  updated_at DATETIME(6) NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='Recurring tasks';

-- migrate:down
DROP TABLE slate_recurring_tasks;
ALTER TABLE slate_jobs DROP INDEX slate_jobs_unique, DROP COLUMN active_unique_key, DROP COLUMN unique_key;
