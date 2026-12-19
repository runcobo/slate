-- migrate:up
CREATE TABLE slate_jobs (
  id bigserial PRIMARY KEY,
  job_name text NOT NULL,
  queue text NOT NULL,
  priority bigint NOT NULL,
  arguments text NOT NULL,
  status text NOT NULL,
  run_at timestamptz NOT NULL,
  attempts bigint NOT NULL,
  max_attempts bigint NOT NULL,
  claimed_by bigint,
  claimed_at timestamptz,
  error_class text,
  error_message text,
  finished_at timestamptz,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
COMMENT ON TABLE slate_jobs IS 'Queue jobs';
COMMENT ON COLUMN slate_jobs.job_name IS 'Job name';
COMMENT ON COLUMN slate_jobs.queue IS 'Queue name';
COMMENT ON COLUMN slate_jobs.priority IS 'Priority';
COMMENT ON COLUMN slate_jobs.arguments IS 'Arguments';
COMMENT ON COLUMN slate_jobs.status IS 'Status';
COMMENT ON COLUMN slate_jobs.run_at IS 'Run at';
COMMENT ON COLUMN slate_jobs.attempts IS 'Attempts';
COMMENT ON COLUMN slate_jobs.max_attempts IS 'Max attempts';
COMMENT ON COLUMN slate_jobs.claimed_by IS 'Claiming process';
COMMENT ON COLUMN slate_jobs.claimed_at IS 'Claimed at';
COMMENT ON COLUMN slate_jobs.error_class IS 'Error class';
COMMENT ON COLUMN slate_jobs.error_message IS 'Error message';
COMMENT ON COLUMN slate_jobs.finished_at IS 'Finished at';
CREATE INDEX slate_jobs_ready ON slate_jobs (queue, priority, id) WHERE status = 'ready';
CREATE INDEX slate_jobs_scheduled ON slate_jobs (run_at) WHERE status = 'scheduled';
CREATE INDEX slate_jobs_running ON slate_jobs (claimed_by) WHERE status = 'running';
CREATE INDEX slate_jobs_finished ON slate_jobs (status, finished_at) WHERE finished_at IS NOT NULL;

CREATE TABLE slate_processes (
  id bigserial PRIMARY KEY,
  hostname text NOT NULL,
  pid bigint NOT NULL,
  config text NOT NULL,
  last_heartbeat_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
COMMENT ON TABLE slate_processes IS 'Queue processes';
COMMENT ON COLUMN slate_processes.hostname IS 'Hostname';
COMMENT ON COLUMN slate_processes.pid IS 'Process ID';
COMMENT ON COLUMN slate_processes.config IS 'Queue configuration';
COMMENT ON COLUMN slate_processes.last_heartbeat_at IS 'Last heartbeat';
CREATE INDEX slate_processes_heartbeat ON slate_processes (last_heartbeat_at);

-- migrate:down
DROP TABLE slate_processes;
DROP TABLE slate_jobs;
