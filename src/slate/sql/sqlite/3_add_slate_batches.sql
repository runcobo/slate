-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN batch_id INTEGER;
CREATE INDEX slate_jobs_batch ON slate_jobs (batch_id, status) WHERE batch_id IS NOT NULL;

CREATE TABLE slate_batches (
  id INTEGER PRIMARY KEY,
  description TEXT,
  callbacks TEXT NOT NULL,
  sealed_at DATETIME,
  failed_at DATETIME,
  finished_at DATETIME,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);
CREATE INDEX slate_batches_open ON slate_batches (id) WHERE sealed_at IS NOT NULL AND finished_at IS NULL;
CREATE INDEX slate_batches_finished ON slate_batches (finished_at) WHERE finished_at IS NOT NULL;

-- migrate:down
DROP TABLE slate_batches;
DROP INDEX slate_jobs_batch;
ALTER TABLE slate_jobs DROP COLUMN batch_id;
