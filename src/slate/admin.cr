module Slate
  # Looks at and fixes the queue tables: `Admin.new(db).run(ARGV)`. A worker entry that
  # passes its arguments here answers `bin/worker status` where the worker runs.
  class Admin
    USAGE = <<-TEXT
      Usage: worker COMMAND [options]

        (no command)                Run the worker
        status                      Jobs per queue and state, worker processes, recurring jobs
        failed [--limit N]          Latest failed and discarded jobs (default 20)
        retry ID... | --all         Run failed or discarded jobs again from their first attempt
        discard ID...               Discard scheduled or ready jobs
        delete ID... | --all        Delete failed or discarded jobs
        prune --older-than 7d       Delete ended jobs and batches older than this (d, h or m)
        batches [--limit N]         Latest batches and their progress (default 20)
      TEXT

    STATES   = %w(scheduled ready running failed discarded finished)
    MESSAGES = 80
    NONE     = [] of DB::Any

    @store : Store

    @db : DB::Database

    # `source` is a database or crsql `Queries` opened on one.
    def initialize(source, @output : IO = STDOUT)
      database = Slate.executor(source)
      raise ArgumentError.new("Slate::Admin needs a DB::Database, not one connection") unless database.is_a?(DB::Database)
      @db = database
      @store = Store.for(@db)
    end

    def run(args : Array(String)) : Nil
      args = args.dup
      case args.shift?
      when "help", "--help", "-h" then @output.puts USAGE
      when "status"               then no_arguments(args) { status }
      when "failed"               then failed(limit(args))
      when "batches"              then batches(limit(args))
      when "retry"                then retry(args)
      when "discard"              then discard(args)
      when "delete"               then delete(args)
      when "prune"                then prune(args)
      else                             raise ArgumentError.new(USAGE)
      end
    end

    private def status : Nil
      counts = Hash(String, Hash(String, Int64)).new { |hash, key| hash[key] = {} of String => Int64 }
      @store.all(@db, "SELECT queue, status, count(*) FROM slate_jobs GROUP BY queue, status ORDER BY queue",
        NONE, {String, String, Int64}).each { |queue, state, count| counts[queue][state] = count }
      table(["QUEUE"] + STATES.map(&.upcase), counts.map { |queue, states| [queue] + STATES.map { |state| (states[state]? || 0).to_s } })
      @output.puts
      processes = @store.all(@db, "SELECT id, hostname, pid, last_heartbeat_at FROM slate_processes ORDER BY id",
        NONE, {Int64, String, Int64, Time})
      table(%w(PROCESS HOSTNAME PID LAST_HEARTBEAT), processes.map { |row| [row[0].to_s, row[1], row[2].to_s, time(row[3])] })
      @output.puts
      recurring = @store.all(@db, "SELECT name, last_run_at FROM slate_recurring_tasks ORDER BY name", NONE, {String, Time})
      table(%w(RECURRING LAST_RUN), recurring.map { |name, last_run| [name, time(last_run)] })
      @output.puts
      open = @store.all(@db, "SELECT count(*) FROM slate_batches WHERE finished_at IS NULL", NONE, Int64).first
      @output.puts "Unfinished batches: #{open}"
    end

    private def failed(limit : Int32) : Nil
      rows = @store.all(@db, "SELECT id, job_name, queue, status, attempts, error_class, error_message, finished_at " \
                             "FROM slate_jobs WHERE status IN ('failed', 'discarded') ORDER BY id DESC LIMIT #{limit}",
        NONE, {Int64, String, String, String, Int64, String?, String?, Time?})
      table(%w(ID JOB QUEUE STATUS ATTEMPTS ERROR MESSAGE ENDED), rows.map do |row|
        [row[0].to_s, row[1], row[2], row[3], row[4].to_s, row[5] || "", one_line(row[6]), row[7].try { |at| time(at) } || ""]
      end)
    end

    private def batches(limit : Int32) : Nil
      rows = @store.all(@db, <<-SQL, NONE, {Int64, String?, Int64, Int64, Int64, Time?, Time?})
        SELECT batch.id, batch.description,
          count(CASE WHEN job.status IN (#{Store::PENDING}) THEN 1 END),
          count(CASE WHEN job.status = 'finished' THEN 1 END),
          count(CASE WHEN job.status IN ('failed', 'discarded') THEN 1 END),
          batch.sealed_at, batch.finished_at
        FROM slate_batches AS batch LEFT JOIN slate_jobs AS job ON job.batch_id = batch.id
        GROUP BY batch.id, batch.description, batch.sealed_at, batch.finished_at
        ORDER BY batch.id DESC LIMIT #{limit}
        SQL
      table(%w(BATCH DESCRIPTION PENDING FINISHED FAILED STATE), rows.map do |row|
        state = row[6] ? "finished" : row[5] ? "running" : "open"
        [row[0].to_s, one_line(row[1]), row[2].to_s, row[3].to_s, row[4].to_s, state]
      end)
    end

    private def retry(args : Array(String)) : Nil
      count = retry_jobs(args == ["--all"] ? nil : ids(args))
      @output.puts "Retrying #{count} job#{count == 1 ? "" : "s"}"
    end

    private def discard(args : Array(String)) : Nil
      count = discard_jobs(ids(args))
      @output.puts "Discarded #{count} job#{count == 1 ? "" : "s"}"
    end

    private def delete(args : Array(String)) : Nil
      count = delete_jobs(args == ["--all"] ? nil : ids(args))
      @output.puts "Deleted #{count} job#{count == 1 ? "" : "s"}"
    end

    # Deletes failed or discarded jobs, except those of unfinished batches: these ids, or
    # all of them with nil. Returns how many.
    def delete_jobs(ids : Array(Int64)?) : Int64
      return 0_i64 if ids && ids.empty?
      filter = ids ? " AND id IN (#{ids.join(", ")})" : ""
      @store.changed(@db, "DELETE FROM slate_jobs WHERE status IN ('failed', 'discarded')#{filter} AND (batch_id IS NULL " \
                          "OR batch_id NOT IN (SELECT batch.id FROM slate_batches AS batch WHERE batch.finished_at IS NULL))", NONE)
    end

    # Runs failed or discarded jobs again from their first attempt: these ids, or all of
    # them with nil. Returns how many.
    def retry_jobs(ids : Array(Int64)?) : Int64
      return 0_i64 if ids && ids.empty?
      now = Time.utc
      filter = ids ? " AND id IN (#{ids.join(", ")})" : ""
      count = @store.changed(@db, "UPDATE slate_jobs SET status = 'ready', attempts = 0, run_at = ?, claimed_by = NULL, " \
                                  "claimed_at = NULL, finished_at = NULL, updated_at = ? WHERE status IN ('failed', 'discarded')#{filter}",
        [now, now] of DB::Any)
      @store.notify(@db, Group::ALL) if count > 0
      count
    end

    # Discards scheduled or ready jobs. Returns how many.
    def discard_jobs(ids : Array(Int64)) : Int64
      return 0_i64 if ids.empty?
      now = Time.utc
      @store.changed(@db, "UPDATE slate_jobs SET status = 'discarded', finished_at = ?, updated_at = ? " \
                          "WHERE status IN ('scheduled', 'ready') AND id IN (#{ids.join(", ")})", [now, now] of DB::Any)
    end

    # Makes scheduled jobs (retries included) ready now, keeping their attempts. Returns how many.
    def run_now(ids : Array(Int64)) : Int64
      return 0_i64 if ids.empty?
      now = Time.utc
      count = @store.changed(@db, "UPDATE slate_jobs SET status = 'ready', run_at = ?, updated_at = ? " \
                                  "WHERE status = 'scheduled' AND id IN (#{ids.join(", ")})", [now, now] of DB::Any)
      @store.notify(@db, Group::ALL) if count > 0
      count
    end

    private def prune(args : Array(String)) : Nil
      raise ArgumentError.new(USAGE) unless args.size == 2 && args[0] == "--older-than"
      before = Time.utc - duration(args[1])
      jobs = %w(finished failed discarded).sum do |state|
        total = 0_i64
        while (count = @store.prune_jobs(@db, state, before)) > 0
          total += count
        end
        total
      end
      batches = 0_i64
      while (count = @store.prune_batches(@db, before)) > 0
        batches += count
      end
      @output.puts "Deleted #{jobs} jobs and #{batches} batches"
    end

    private def no_arguments(args : Array(String), &) : Nil
      raise ArgumentError.new(USAGE) unless args.empty?
      yield
    end

    private def limit(args : Array(String)) : Int32
      return 20 if args.empty?
      raise ArgumentError.new(USAGE) unless args.size == 2 && args[0] == "--limit"
      value = args[1].to_i32? || raise ArgumentError.new("--limit must be a number")
      raise ArgumentError.new("--limit must be positive") unless value > 0
      value
    end

    private def ids(args : Array(String)) : Array(Int64)
      raise ArgumentError.new(USAGE) if args.empty?
      args.map { |arg| arg.to_i64? || raise ArgumentError.new("Job ids are numbers: #{arg}") }
    end

    private def duration(text : String) : Time::Span
      match = /\A(\d+)([dhm])\z/.match(text) || raise ArgumentError.new("--older-than takes a number of days, hours or minutes, such as 7d")
      amount = match[1].to_i
      case match[2]
      when "d" then amount.days
      when "h" then amount.hours
      else          amount.minutes
      end
    end

    private def time(value : Time) : String
      value.to_utc.to_s("%Y-%m-%d %H:%M:%S")
    end

    private def one_line(text : String?) : String
      (text || "").gsub(/\s+/, " ")[0, MESSAGES]
    end

    private def table(headers : Array(String), rows : Array(Array(String))) : Nil
      widths = headers.map_with_index { |header, index| ([header] + rows.map { |row| row[index]? || "" }).max_of(&.size) }
      [headers].concat(rows).each do |row|
        @output.puts headers.each_index.map { |index| (row[index]? || "").ljust(widths[index]) }.join("  ").rstrip
      end
      @output.puts "(none)" if rows.empty?
    end
  end
end
