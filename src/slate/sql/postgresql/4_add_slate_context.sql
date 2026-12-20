-- migrate:up
ALTER TABLE slate_jobs ADD COLUMN context text;
COMMENT ON COLUMN slate_jobs.context IS 'Context from the enqueuing request, as JSON';

-- migrate:down
ALTER TABLE slate_jobs DROP COLUMN context;
