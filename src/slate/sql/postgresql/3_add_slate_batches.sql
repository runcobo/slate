-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN batch_id bigint;
COMMENT ON COLUMN slate_jobs.batch_id IS 'Batch';
CREATE INDEX slate_jobs_batch ON slate_jobs (batch_id, status) WHERE batch_id IS NOT NULL;

CREATE TABLE slate_batches (
  id bigserial PRIMARY KEY,
  description text,
  callbacks text NOT NULL,
  sealed_at timestamptz,
  failed_at timestamptz,
  finished_at timestamptz,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
COMMENT ON TABLE slate_batches IS 'Job batches';
COMMENT ON COLUMN slate_batches.description IS 'Description';
COMMENT ON COLUMN slate_batches.callbacks IS 'Callback jobs';
COMMENT ON COLUMN slate_batches.sealed_at IS 'Sealed at';
COMMENT ON COLUMN slate_batches.failed_at IS 'First failure at';
COMMENT ON COLUMN slate_batches.finished_at IS 'Finished at';
CREATE INDEX slate_batches_open ON slate_batches (id) WHERE sealed_at IS NOT NULL AND finished_at IS NULL;
CREATE INDEX slate_batches_finished ON slate_batches (finished_at) WHERE finished_at IS NOT NULL;

-- migrate:down
DROP TABLE slate_batches;
DROP INDEX slate_jobs_batch;
ALTER TABLE slate_jobs DROP COLUMN batch_id;
