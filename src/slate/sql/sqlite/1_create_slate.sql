-- migrate:up
CREATE TABLE slate_jobs (
  id INTEGER PRIMARY KEY,
  job_name TEXT NOT NULL,
  queue TEXT NOT NULL,
  priority INTEGER NOT NULL,
  arguments TEXT NOT NULL,
  status TEXT NOT NULL,
  run_at DATETIME NOT NULL,
  attempts INTEGER NOT NULL,
  max_attempts INTEGER NOT NULL,
  claimed_by INTEGER,
  claimed_at DATETIME,
  error_class TEXT,
  error_message TEXT,
  finished_at DATETIME,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);
CREATE INDEX slate_jobs_ready ON slate_jobs (queue, priority, id) WHERE status = 'ready';
CREATE INDEX slate_jobs_scheduled ON slate_jobs (run_at) WHERE status = 'scheduled';
CREATE INDEX slate_jobs_running ON slate_jobs (claimed_by) WHERE status = 'running';
CREATE INDEX slate_jobs_finished ON slate_jobs (status, finished_at) WHERE finished_at IS NOT NULL;

CREATE TABLE slate_processes (
  id INTEGER PRIMARY KEY,
  hostname TEXT NOT NULL,
  pid INTEGER NOT NULL,
  config TEXT NOT NULL,
  last_heartbeat_at DATETIME NOT NULL,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);
CREATE INDEX slate_processes_heartbeat ON slate_processes (last_heartbeat_at);

-- migrate:down
DROP TABLE slate_processes;
DROP TABLE slate_jobs;
