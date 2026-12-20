-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN context TEXT NULL COMMENT 'Context from the enqueuing request, as JSON';

-- migrate:down
ALTER TABLE slate_jobs DROP COLUMN context;
