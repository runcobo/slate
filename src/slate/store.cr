module Slate
  # The database engines the queue supports, found from the connection URL.
  enum Engine
    Postgresql
    Mysql
    Sqlite
  end

  # Where queries run: a database (each statement takes a pooled connection) or one
  # connection, such as a transaction's.
  alias Executor = DB::Database | DB::Connection

  # The executor behind what a caller passes: a database, a connection, a transaction
  # or crsql-generated `Queries` (inside its transaction when it has one).
  def self.executor(source : DB::Database | DB::Connection) : Executor
    source
  end

  # :ditto:
  def self.executor(source : DB::Transaction) : Executor
    source.connection
  end

  # :ditto:
  def self.executor(source : T) : Executor forall T
    {% if T.instance_vars.any? { |var| var.name == "transaction" } && T.instance_vars.any? { |var| var.name == "db" } %}
      source.@transaction.try(&.connection) || source.@db
    {% else %}
      {% raise "Slate needs a DB::Database, DB::Connection, DB::Transaction or crsql Queries, not #{T}" %}
    {% end %}
  end

  # :nodoc:
  record Claimed, id : Int64, job_name : String, queue : String, priority : Int64,
    arguments : String, attempts : Int32, max_attempts : Int32, enqueued_at : Time, context : String? = nil

  # :nodoc:
  # The queue's SQL for one engine. Statements use `?` placeholders, numbered for
  # PostgreSQL. Statements that move many rows work in batches of BATCH.
  class Store
    BATCH   = 1000
    PENDING = "'scheduled', 'ready', 'running'"

    getter engine : Engine

    def initialize(@engine : Engine)
    end

    @@stores = {} of UInt64 => Store
    @@mutex = Mutex.new

    # The store for a database's engine, found once per database from its driver.
    def self.for(executor : Executor) : Store
      if executor.is_a?(DB::Database)
        @@mutex.synchronize do
          @@stores[executor.object_id] ||= executor.using_connection { |connection| new(engine_of(connection)) }
        end
      else
        new(engine_of(executor))
      end
    end

    def self.engine_of(connection : DB::Connection) : Engine
      name = connection.class.name
      return Engine::Postgresql if name.starts_with?("PG::")
      return Engine::Mysql if name.starts_with?("MySql::")
      return Engine::Sqlite if name.starts_with?("SQLite3::")
      raise ArgumentError.new("Slate supports PostgreSQL, MySQL and SQLite, not #{name}")
    end

    def postgresql? : Bool
      @engine.postgresql?
    end

    def mysql? : Bool
      @engine.mysql?
    end

    # Inserts a job; nil when a unique job with the same key is not finished yet.
    def enqueue(e : Executor, job_name : String, queue : String, priority : Int64, arguments : String, status : String,
                run_at : Time, max_attempts : Int64, unique_key : String?, batch_id : Int64?, now : Time,
                context : String? = nil) : Int64?
      columns = "job_name, queue, priority, arguments, status, run_at, attempts, max_attempts, unique_key, batch_id, context, created_at, updated_at"
      values = "?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?"
      args = args(job_name, queue, priority, arguments, status, run_at, max_attempts, unique_key, batch_id, context, now, now)
      case @engine
      in .postgresql?
        one?(e, "INSERT INTO slate_jobs (#{columns}) VALUES (#{values}) " \
                "ON CONFLICT (job_name, unique_key) WHERE unique_key IS NOT NULL AND status IN (#{PENDING}) DO NOTHING RETURNING id", args, Int64)
      in .sqlite?
        one?(e, "INSERT INTO slate_jobs (#{columns}) VALUES (#{values}) ON CONFLICT DO NOTHING RETURNING id", args, Int64)
      in .mysql?
        # The driver does not set CLIENT_FOUND_ROWS, so a duplicate changes no row.
        result = exec(e, "INSERT INTO slate_jobs (#{columns}) VALUES (#{values}) ON DUPLICATE KEY UPDATE id = id", args)
        result.rows_affected > 0 ? result.last_insert_id.to_i64 : nil
      end
    end

    # Wakes listening workers once the transaction commits (PostgreSQL).
    def notify(e : Executor, queue : String) : Nil
      exec(e, "SELECT pg_notify('#{CHANNEL}', ?::text)", args(queue)) if postgresql?
    end

    def find_unique(e : Executor, job_name : String, unique_key : String) : {Int64, String, Time}?
      column = mysql? ? "active_unique_key = ?" : "unique_key = ? AND status IN (#{PENDING})"
      all(e, "SELECT id, queue, run_at FROM slate_jobs WHERE job_name = ? AND #{column}",
        args(job_name, unique_key), {Int64, String, Time}).first?
    end

    CLAIMED = "id, job_name, queue, priority, arguments, attempts, max_attempts, created_at, context"

    def claim(db : DB::Database, queue : String, limit : Int64, process_id : Int64, now : Time) : Array(Claimed)
      rows = [] of {Int64, String, String, Int64, String, Int64, Int64, Time, String?}
      types = {Int64, String, String, Int64, String, Int64, Int64, Time, String?}
      mark = "status = 'running', attempts = attempts + 1, claimed_by = ?, claimed_at = ?, updated_at = ?"
      case @engine
      in .postgresql?
        rows = all(db, "UPDATE slate_jobs SET #{mark} WHERE id IN (SELECT candidate.id FROM slate_jobs AS candidate " \
                       "WHERE candidate.status = 'ready' AND candidate.queue = ? ORDER BY candidate.priority, candidate.id " \
                       "LIMIT ?::bigint FOR UPDATE SKIP LOCKED) RETURNING #{CLAIMED}",
          args(process_id, now, now, queue, limit), types)
      in .sqlite?
        rows = all(db, "UPDATE slate_jobs SET #{mark} WHERE id IN (SELECT candidate.id FROM slate_jobs AS candidate " \
                       "WHERE candidate.status = 'ready' AND candidate.queue = ? ORDER BY candidate.priority, candidate.id " \
                       "LIMIT ?) RETURNING #{CLAIMED}",
          args(process_id, now, now, queue, limit), types)
      in .mysql?
        # MySQL cannot limit a subquery inside UPDATE: lock, mark, then read.
        db.transaction do |tx|
          c = tx.connection
          ids = all(c, "SELECT id FROM slate_jobs WHERE status = 'ready' AND queue = ? ORDER BY priority, id " \
                       "LIMIT ? FOR UPDATE SKIP LOCKED", args(queue, limit), Int64)
          next if ids.empty?
          exec(c, "UPDATE slate_jobs SET #{mark} WHERE id IN (#{marks(ids.size)})",
            args(process_id, now, now) + ids.map(&.as(DB::Any)))
          rows = all(c, "SELECT #{CLAIMED} FROM slate_jobs WHERE id IN (#{marks(ids.size)})", ids.map(&.as(DB::Any)), types)
        end
      end
      rows.map { |row| Claimed.new(row[0], row[1], row[2], row[3], row[4], row[5].to_i32, row[6].to_i32, row[7], row[8]) }
        .sort_by! { |job| {job.priority, job.id} }
    end

    def ready_queues(e : Executor) : Array(String)
      all(e, "SELECT DISTINCT queue FROM slate_jobs WHERE status = 'ready'", args, String)
    end

    def finish_job(e : Executor, id : Int64, process_id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_jobs SET status = 'finished', claimed_by = NULL, finished_at = ?, updated_at = ? " \
                 "WHERE id = ? AND status = 'running' AND claimed_by = ?", args(now, now, id, process_id))
    end

    def reschedule_job(e : Executor, id : Int64, process_id : Int64, run_at : Time, error_class : String,
                       error_message : String, now : Time) : Int64
      changed(e, "UPDATE slate_jobs SET status = 'scheduled', run_at = ?, claimed_by = NULL, claimed_at = NULL, " \
                 "error_class = ?, error_message = ?, updated_at = ? WHERE id = ? AND status = 'running' AND claimed_by = ?",
        args(run_at, error_class, error_message, now, id, process_id))
    end

    def fail_job(e : Executor, id : Int64, process_id : Int64, status : String, error_class : String,
                 error_message : String, now : Time) : Int64
      changed(e, "UPDATE slate_jobs SET status = ?, claimed_by = NULL, error_class = ?, error_message = ?, " \
                 "finished_at = ?, updated_at = ? WHERE id = ? AND status = 'running' AND claimed_by = ?",
        args(status, error_class, error_message, now, now, id, process_id))
    end

    # Puts back a process's running jobs at a graceful shutdown, without counting the run.
    def return_running_jobs(e : Executor, process_id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_jobs SET status = 'ready', attempts = attempts - 1, claimed_by = NULL, claimed_at = NULL, " \
                 "updated_at = ? WHERE claimed_by = ? AND status = 'running'", args(now, process_id))
    end

    def promote_scheduled_jobs(e : Executor, due_before : Time, now : Time) : Int64
      update = "UPDATE slate_jobs SET status = 'ready', updated_at = ?"
      if mysql?
        changed(e, "#{update} WHERE status = 'scheduled' AND run_at <= ? ORDER BY run_at LIMIT #{BATCH}",
          args(now, due_before))
      else
        changed(e, "#{update} WHERE id IN (SELECT candidate.id FROM slate_jobs AS candidate WHERE candidate.status = 'scheduled' " \
                   "AND candidate.run_at <= ? ORDER BY candidate.run_at LIMIT #{BATCH}#{skip_locked})", args(now, due_before))
      end
    end

    # Deletes ended jobs, keeping those of unfinished batches.
    def prune_jobs(e : Executor, status : String, before : Time) : Int64
      open_batch = "SELECT batch.id FROM slate_batches AS batch WHERE batch.finished_at IS NULL"
      if mysql?
        changed(e, "DELETE FROM slate_jobs WHERE status = ? AND finished_at < ? " \
                   "AND (batch_id IS NULL OR batch_id NOT IN (#{open_batch})) ORDER BY finished_at LIMIT #{BATCH}",
          args(status, before))
      else
        changed(e, "DELETE FROM slate_jobs WHERE id IN (SELECT candidate.id FROM slate_jobs AS candidate " \
                   "WHERE candidate.status = ? AND candidate.finished_at < ? AND (candidate.batch_id IS NULL OR " \
                   "candidate.batch_id NOT IN (#{open_batch})) ORDER BY candidate.finished_at LIMIT #{BATCH}#{skip_locked})",
          args(status, before))
      end
    end

    def register_process(e : Executor, hostname : String, pid : Int64, config : String, now : Time) : Int64
      insert(e, "INSERT INTO slate_processes (hostname, pid, config, last_heartbeat_at, created_at, updated_at) " \
                "VALUES (?, ?, ?, ?, ?, ?)", args(hostname, pid, config, now, now, now))
    end

    def heartbeat(e : Executor, id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_processes SET last_heartbeat_at = ?, updated_at = ? WHERE id = ?", args(now, now, id))
    end

    def deregister_process(e : Executor, id : Int64) : Int64
      changed(e, "DELETE FROM slate_processes WHERE id = ?", args(id))
    end

    def dead_processes(e : Executor, before : Time) : Array(Int64)
      all(e, "SELECT id FROM slate_processes WHERE last_heartbeat_at < ? ORDER BY id", args(before), Int64)
    end

    # The process that deletes the row puts back its jobs.
    def delete_dead_process(e : Executor, id : Int64, before : Time) : Int64
      changed(e, "DELETE FROM slate_processes WHERE id = ? AND last_heartbeat_at < ?", args(id, before))
    end

    # Jobs of a dead process that used their last run: a job that keeps killing its process stops here.
    def fail_exhausted_jobs(e : Executor, process_id : Int64, error_class : String, error_message : String, now : Time) : Int64
      changed(e, "UPDATE slate_jobs SET status = 'failed', claimed_by = NULL, error_class = ?, error_message = ?, " \
                 "finished_at = ?, updated_at = ? WHERE claimed_by = ? AND status = 'running' AND attempts >= max_attempts",
        args(error_class, error_message, now, now, process_id))
    end

    def release_running_jobs(e : Executor, process_id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_jobs SET status = 'ready', claimed_by = NULL, claimed_at = NULL, updated_at = ? " \
                 "WHERE claimed_by = ? AND status = 'running'", args(now, process_id))
    end

    # A recurring task's row, added the first time a process sees it.
    def add_recurring_task(e : Executor, name : String, now : Time) : Nil
      insert = "INSERT INTO slate_recurring_tasks (name, last_run_at, created_at, updated_at) VALUES (?, ?, ?, ?)"
      conflict = mysql? ? "ON DUPLICATE KEY UPDATE name = name" : "ON CONFLICT (name) DO NOTHING"
      exec(e, "#{insert} #{conflict}", args(name, Time::UNIX_EPOCH, now, now))
    end

    # The process that moves last_run_at forward enqueues the run.
    def claim_recurring_run(e : Executor, name : String, run_at : Time, now : Time) : Int64
      changed(e, "UPDATE slate_recurring_tasks SET last_run_at = ?, updated_at = ? WHERE name = ? AND last_run_at < ?",
        args(run_at, now, name, run_at))
    end

    def create_batch(e : Executor, description : String?, callbacks : String, now : Time) : Int64
      insert(e, "INSERT INTO slate_batches (description, callbacks, created_at, updated_at) VALUES (?, ?, ?, ?)",
        args(description, callbacks, now, now))
    end

    def seal_batch(e : Executor, id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_batches SET sealed_at = ?, updated_at = ? WHERE id = ?", args(now, now, id))
    end

    def batch_progress(e : Executor, batch_id : Int64) : Array({String, Int64})
      all(e, "SELECT status, count(*) FROM slate_jobs WHERE batch_id = ? GROUP BY status", args(batch_id), {String, Int64})
    end

    # Sealed batches not finished yet; workers check them for their end.
    def open_batches(e : Executor) : Array({Int64, String, Time?})
      all(e, "SELECT id, callbacks, failed_at FROM slate_batches WHERE sealed_at IS NOT NULL AND finished_at IS NULL " \
             "ORDER BY id LIMIT 100", args, {Int64, String, Time?})
    end

    # The process that marks the first failure enqueues on_death.
    def mark_batch_failed(e : Executor, id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_batches SET failed_at = ?, updated_at = ? WHERE id = ? AND failed_at IS NULL", args(now, now, id))
    end

    # The process that finishes the batch enqueues on_success and on_complete.
    def finish_batch(e : Executor, id : Int64, now : Time) : Int64
      changed(e, "UPDATE slate_batches SET finished_at = ?, updated_at = ? WHERE id = ? AND sealed_at IS NOT NULL " \
                 "AND finished_at IS NULL", args(now, now, id))
    end

    def prune_batches(e : Executor, before : Time) : Int64
      if mysql?
        changed(e, "DELETE FROM slate_batches WHERE finished_at < ? ORDER BY finished_at LIMIT #{BATCH}", args(before))
      else
        changed(e, "DELETE FROM slate_batches WHERE id IN (SELECT candidate.id FROM slate_batches AS candidate " \
                   "WHERE candidate.finished_at < ? ORDER BY candidate.finished_at LIMIT #{BATCH}#{skip_locked})", args(before))
      end
    end

    private def args(*values) : Array(DB::Any)
      list = Array(DB::Any).new(values.size)
      values.each { |value| list << value }
      list
    end

    # Runs a statement and returns how many rows it changed.
    def changed(e : Executor, sql : String, args : Array(DB::Any)) : Int64
      exec(e, sql, args).rows_affected
    end

    def exec(e : Executor, sql : String, args : Array(DB::Any)) : DB::ExecResult
      e.exec(placeholders(sql), args: args)
    end

    def all(e : Executor, sql : String, args : Array(DB::Any), as types)
      e.query_all(placeholders(sql), args: args, as: types)
    end

    def one?(e : Executor, sql : String, args : Array(DB::Any), as type)
      all(e, sql, args, type).first?
    end

    # Inserts a row and returns its id.
    private def insert(e : Executor, sql : String, args : Array(DB::Any)) : Int64
      return exec(e, sql, args).last_insert_id.to_i64 if mysql?
      all(e, "#{sql} RETURNING id", args, Int64).first
    end

    private def skip_locked : String
      postgresql? ? " FOR UPDATE SKIP LOCKED" : ""
    end

    private def marks(count : Int32) : String
      Array.new(count, "?").join(", ")
    end

    # PostgreSQL numbers its placeholders: `?` becomes `$1`, `$2`, ...
    def placeholders(sql : String) : String
      return sql unless postgresql?
      index = 0
      sql.gsub("?") { "$#{index += 1}" }
    end
  end
end
