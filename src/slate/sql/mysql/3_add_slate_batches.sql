-- migrate:up
ALTER TABLE slate_jobs
  ADD COLUMN batch_id BIGINT NULL COMMENT 'Batch',
  ADD KEY slate_jobs_batch (batch_id, status);

CREATE TABLE slate_batches (
  id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  description TEXT NULL COMMENT 'Description',
  callbacks TEXT NOT NULL COMMENT 'Callback jobs',
  sealed_at DATETIME(6) NULL COMMENT 'Sealed at',
  failed_at DATETIME(6) NULL COMMENT 'First failure at',
  finished_at DATETIME(6) NULL COMMENT 'Finished at',
  created_at DATETIME(6) NOT NULL,
  updated_at DATETIME(6) NOT NULL,
  KEY slate_batches_open (finished_at, sealed_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='Job batches';

-- migrate:down
DROP TABLE slate_batches;
ALTER TABLE slate_jobs DROP KEY slate_jobs_batch, DROP COLUMN batch_id;
