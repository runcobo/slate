-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN context TEXT;

-- migrate:down
ALTER TABLE slate_jobs DROP COLUMN context;
