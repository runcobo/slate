-- migrate:up
CREATE TABLE slate_jobs (
  id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  job_name VARCHAR(255) NOT NULL COMMENT 'Job name',
  queue VARCHAR(255) NOT NULL COMMENT 'Queue name',
  priority BIGINT NOT NULL COMMENT 'Priority',
  arguments MEDIUMTEXT NOT NULL COMMENT 'Arguments',
  status VARCHAR(32) NOT NULL COMMENT 'Status',
  run_at DATETIME(6) NOT NULL COMMENT 'Run at',
  attempts BIGINT NOT NULL COMMENT 'Attempts',
  max_attempts BIGINT NOT NULL COMMENT 'Max attempts',
  claimed_by BIGINT NULL COMMENT 'Claiming process',
  claimed_at DATETIME(6) NULL COMMENT 'Claimed at',
  error_class VARCHAR(255) NULL COMMENT 'Error class',
  error_message TEXT NULL COMMENT 'Error message',
  finished_at DATETIME(6) NULL COMMENT 'Finished at',
  created_at DATETIME(6) NOT NULL,
  updated_at DATETIME(6) NOT NULL,
  KEY slate_jobs_ready (status, queue, priority, id),
  KEY slate_jobs_scheduled (status, run_at),
  KEY slate_jobs_running (claimed_by, status),
  KEY slate_jobs_finished (status, finished_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='Queue jobs';

CREATE TABLE slate_processes (
  id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  hostname VARCHAR(255) NOT NULL COMMENT 'Hostname',
  pid BIGINT NOT NULL COMMENT 'Process ID',
  config TEXT NOT NULL COMMENT 'Queue configuration',
  last_heartbeat_at DATETIME(6) NOT NULL COMMENT 'Last heartbeat',
  created_at DATETIME(6) NOT NULL,
  updated_at DATETIME(6) NOT NULL,
  KEY slate_processes_heartbeat (last_heartbeat_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='Queue processes';

-- migrate:down
DROP TABLE slate_processes;
DROP TABLE slate_jobs;
