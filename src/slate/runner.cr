module Slate
  Log = ::Log.for("slate")

  # PostgreSQL channel that enqueues notify and workers listen on.
  CHANNEL = "slate_jobs"

  MAX_ERROR_MESSAGE = 2000

  # Raised by `Job#retry_job`: the worker runs the job again after `wait`.
  class RetryJob < Exception
    getter wait : Time::Span

    def initialize(@wait : Time::Span, reason : String? = nil, cause : Exception? = nil)
      super(reason || "Retry in #{@wait}", cause)
    end
  end

  # Raised into `on_failed` for a stored job whose name no class answers to.
  class UnknownJobError < Exception
  end

  # Runs jobs in this process until SIGTERM or SIGINT, then waits for running jobs up
  # to `shutdown_timeout` and puts back the ones still running.
  #
  # `queues` is a list in strict order (`[:urgent, :default, :*]`) or weights
  # (`{urgent: 3, default: 1}`); `concurrency` is how many jobs run at once. Add groups
  # with their own concurrency and recurring jobs in the block. SLATE_CONCURRENCY,
  # SLATE_QUEUES and SLATE_POLL_INTERVAL (seconds) override the main settings;
  # SLATE_RECURRING=false leaves recurring jobs to other processes.
  #
  # `listen_url` (PostgreSQL only) opens one more connection that waits for new jobs, so
  # they start without waiting for the next poll.
  def self.run(db, **options) : Nil
    runner(db, **options).run
  end

  # :ditto:
  def self.run(db, **options, & : Setup ->) : Nil
    runner(db, **options) { |setup| yield setup }.run
  end

  # A runner to start and stop yourself, for example inside the web process.
  def self.runner(db, **options) : Runner
    runner(db, **options) { }
  end

  # :ditto:
  def self.runner(db, *, worker : Worker = Worker.new, concurrency : Int32 = 5, queues = nil,
                  listen_url : String? = nil, poll_interval : Time::Span = 1.second,
                  heartbeat_interval : Time::Span = 30.seconds, dead_after : Time::Span = 5.minutes,
                  shutdown_timeout : Time::Span = 30.seconds, retain_finished : Time::Span = 1.hour,
                  retain_failed : Time::Span = 7.days, trap_signals : Bool = true,
                  env : Hash(String, String) | ENV.class = ENV, & : Setup ->) : Runner
    if value = env["SLATE_CONCURRENCY"]?
      concurrency = value.to_i32? || raise ArgumentError.new("SLATE_CONCURRENCY must be a number: #{value}")
    end
    if value = env["SLATE_POLL_INTERVAL"]?
      seconds = value.to_f? || raise ArgumentError.new("SLATE_POLL_INTERVAL must be a number of seconds: #{value}")
      poll_interval = seconds.seconds
    end
    main = if value = env["SLATE_QUEUES"]?
             Group.new("main", concurrency, Group.parse_text(value))
           else
             Group.new("main", concurrency, queues)
           end
    setup = Setup.new
    yield setup
    groups = [main] + setup.groups
    check_groups(groups)
    recurring = env["SLATE_RECURRING"]? == "false" ? [] of Recurring : setup.recurring
    database = executor(db)
    raise ArgumentError.new("Slate.run needs a DB::Database, not one connection") unless database.is_a?(DB::Database)
    Runner.new(database, worker, groups,
      recurring: recurring,
      listen_url: listen_url,
      poll_interval: poll_interval,
      heartbeat_interval: heartbeat_interval,
      dead_after: dead_after,
      shutdown_timeout: shutdown_timeout,
      retain_finished: retain_finished,
      retain_failed: retain_failed,
      trap_signals: trap_signals)
  end

  # Claims and runs jobs for its groups of queues, sends heartbeats and does the shared
  # upkeep: making due jobs ready, putting back jobs of dead processes, ending batches,
  # enqueueing recurring jobs and deleting old jobs. Several processes can run at once;
  # each piece of upkeep is safe to repeat.
  class Runner
    # Rows per upkeep statement.
    BATCH = Store::BATCH.to_i64

    # How long claims and enqueues in progress may take at shutdown.
    SETTLE_TIMEOUT = 5.seconds

    getter process_id : Int64? = nil

    # Jobs running per group. A class, because Atomic is a struct and would be copied out of the array.
    class Counter
      @value = Atomic(Int32).new(0)

      def add(delta : Int32) : Nil
        @value.add(delta)
      end

      def get : Int32
        @value.get
      end
    end

    @busy : Array(Counter)
    # Loops claiming or enqueueing jobs right now, which shutdown waits for.
    @working = Counter.new
    # Jobs being performed, for `Job#on_interrupted` at shutdown.
    @running = [] of Job
    @running_lock = Mutex.new
    @wakes : Array(Channel(Nil))
    @halt = Channel(Nil).new
    @stopped = Channel(Nil).new
    @close_listener : Proc(Nil)? = nil
    @started = false

    @store : Store

    def initialize(@db : DB::Database, @worker : Worker, @groups : Array(Group), *,
                   @recurring : Array(Recurring) = [] of Recurring, @listen_url : String? = nil, @poll_interval : Time::Span = 1.second,
                   @heartbeat_interval : Time::Span = 30.seconds, @dead_after : Time::Span = 5.minutes,
                   @shutdown_timeout : Time::Span = 30.seconds, @retain_finished : Time::Span = 1.hour,
                   @retain_failed : Time::Span = 7.days, @trap_signals : Bool = true)
      @store = Store.for(@db)
      @busy = @groups.map { Counter.new }
      @wakes = @groups.map { Channel(Nil).new(1) }
    end

    # Starts, then blocks until `stop` (or SIGTERM / SIGINT) and a graceful shutdown.
    def run : Nil
      if @trap_signals
        Signal::INT.trap { stop }
        Signal::TERM.trap { stop }
      end
      start
      @halt.receive?
      shutdown
    ensure
      if @trap_signals
        Signal::INT.reset
        Signal::TERM.reset
      end
    end

    # Registers the process and starts its fibers without blocking.
    def start : Nil
      return if @started
      @started = true
      register
      listen
      @groups.each_index { |index| spawn(name: "runcobo.queue.#{@groups[index].name}") { fetch_loop(index) } }
      spawn(name: "runcobo.queue.heartbeat") { heartbeat_loop }
      spawn(name: "runcobo.queue.maintenance") { maintenance_loop }
      spawn(name: "runcobo.queue.recurring") { recurring_loop } unless @recurring.empty?
      Log.info &.emit("queue_started", process_id: process_id, groups: @groups.to_json, recurring: @recurring.to_json)
    end

    # Asks the runner to stop; `run` then shuts down and returns.
    def stop : Nil
      @halt.close
    end

    # Stops claiming, waits for running jobs up to the shutdown timeout, puts back the
    # ones still running without counting the attempt, and deregisters.
    def shutdown : Nil
      @halt.close
      @close_listener.try &.call
      settle
      deadline = Time.instant + @shutdown_timeout
      while busy > 0 && Time.instant < deadline
        sleep 20.milliseconds
      end
      interrupt_running
      begin
        @worker.on_shutdown
      rescue error
        Log.error(exception: error) { "on_shutdown raised" }
      end
      if (id = process_id) && busy > 0
        returned = attempt("return_running_jobs") { @store.return_running_jobs(@db, id, Time.utc) }
        Log.warn &.emit("queue_jobs_returned", count: returned || 0_i64, process_id: id)
      end
      if id = process_id
        attempt("deregister") { @store.deregister_process(@db, id) }
      end
      Log.info &.emit("queue_stopped", process_id: id)
    end

    # Runs every job that is ready now in this fiber, one after another, including jobs
    # they enqueue; with `include_scheduled`, also jobs scheduled for later. `only` keeps
    # to these job names and `limit` stops after that many runs. For tests.
    def drain(include_scheduled : Bool = false, only : Array(String)? = nil, limit : Int32? = nil) : Int32
      register
      id = process_id.not_nil!
      count = 0
      loop do
        break if limit && count >= limit
        promote(include_scheduled ? Time.utc + 100.years : Time.utc)
        check_batches
        claimed = claim(@groups.first, Int32::MAX)
        runnable = only ? claimed.select { |job| only.includes?(job.job_name) } : claimed
        runnable = runnable.first(limit - count) if limit
        runnable.each { |job| execute(job) }
        # Claimed jobs left out go back as they were.
        @store.return_running_jobs(@db, id, Time.utc) if runnable.size < claimed.size
        break if runnable.empty?
        count += runnable.size
      end
      count
    ensure
      if id = process_id
        @store.deregister_process(@db, id)
        @process_id = nil
      end
    end

    # Runs a loop's work on the queue, unless the runner is stopping.
    private def working(&) : Nil
      @working.add(1)
      begin
        yield unless stopping?
      ensure
        @working.add(-1)
      end
    end

    # Lets work in progress end. Without this, jobs of a claim that returns too late would
    # stay `running` with no process, and jobs could be enqueued after the shutdown.
    private def settle : Nil
      deadline = Time.instant + SETTLE_TIMEOUT
      while @working.get > 0 && Time.instant < deadline
        sleep 5.milliseconds
      end
    end

    private def busy : Int32
      @busy.sum(&.get)
    end

    private def track(job : Job, &) : Nil
      @running_lock.synchronize { @running << job }
      begin
        yield
      ensure
        @running_lock.synchronize { @running.delete(job) }
      end
    end

    # Calls `on_interrupted` on each job still running after the shutdown wait.
    private def interrupt_running : Nil
      jobs = @running_lock.synchronize { @running.dup }
      jobs.each do |job|
        job.on_interrupted
        Log.warn &.emit("queue_job_interrupted", job_id: job.job_id, job_name: job.class.job_name)
      rescue error
        Log.error(exception: error) { "on_interrupted raised" }
      end
    end

    private def stopping? : Bool
      @halt.closed?
    end

    private def register : Nil
      now = Time.utc
      @process_id = @store.register_process(@db, System.hostname, Process.pid.to_i64, {groups: @groups}.to_json, now)
    end

    private def listen : Nil
      {% if @top_level.has_constant?("PG") %}
        if url = @listen_url
          raise ArgumentError.new("listen_url needs PostgreSQL") unless @store.postgresql?
          connection = PG.connect_listen(url, CHANNEL) { |_notification| wake_all }
          @close_listener = -> { connection.close; nil }
        end
      {% else %}
        raise ArgumentError.new("listen_url needs PostgreSQL (require \"pg\")") if @listen_url
      {% end %}
    end

    private def fetch_loop(index : Int32) : Nil
      group = @groups[index]
      until stopping?
        begin
          working do
            free = group.concurrency - @busy[index].get
            next if free <= 0
            claim(group, free).each do |job|
              @busy[index].add(1)
              spawn(name: "runcobo.queue.job") do
                execute(job)
              ensure
                @busy[index].add(-1)
                wake(index)
              end
            end
          end
        rescue error
          Log.error(exception: error) { "Claiming jobs failed" }
        end
        select
        when @wakes[index].receive
        when @halt.receive?
        when timeout(@poll_interval)
        end
      end
    end

    private def heartbeat_loop : Nil
      until stopping?
        select
        when @halt.receive?
          break
        when timeout(@heartbeat_interval)
        end
        begin
          heartbeat
          recover_dead_processes
          prune
        rescue error
          Log.error(exception: error) { "Queue upkeep failed" }
        end
      end
    end

    private def maintenance_loop : Nil
      until stopping?
        begin
          working { wake_all if promote(Time.utc) > 0 }
        rescue error
          Log.error(exception: error) { "Making scheduled jobs ready failed" }
        end
        begin
          working { wake_all if check_batches > 0 }
        rescue error
          Log.error(exception: error) { "Checking batches failed" }
        end
        select
        when @halt.receive?
        when timeout(@poll_interval)
        end
      end
    end

    # Enqueues each recurring job when its run time comes. Every process with recurring
    # jobs does this; the one that moves the task's last run forward enqueues the run,
    # in the same transaction.
    private def recurring_loop : Nil
      now = Time.utc
      due = @recurring.map(&.schedule.next_after(now))
      until stopping?
        now = Time.utc
        @recurring.each_with_index do |task, index|
          next if due[index] > now
          begin
            working { enqueue_recurring(task, due[index]) }
            due[index] = task.schedule.next_after(now)
          rescue error
            Log.error(exception: error) { "Enqueueing recurring #{task.name} failed" }
          end
        end
        wait = due.min - Time.utc
        select
        when @halt.receive?
        when timeout(wait.clamp(10.milliseconds, @poll_interval))
        end
      end
    end

    # Enqueues the run of the recurring job `name` planned for `run_at`, unless this or
    # another process already enqueued it or a later run. For tests and scripts.
    def enqueue_recurring(name : String, run_at : Time) : Enqueued?
      task = @recurring.find { |item| item.name == name } || raise ArgumentError.new("No recurring job is named #{name}")
      enqueue_recurring(task, run_at)
    end

    private def enqueue_recurring(task : Recurring, run_at : Time) : Enqueued?
      now = Time.utc
      enqueued = nil
      @db.transaction do |tx|
        @store.add_recurring_task(tx.connection, task.name, now)
        next unless @store.claim_recurring_run(tx.connection, task.name, run_at, now) == 1
        enqueued = Slate.enqueue(tx, task.job_class, task.arguments, task.options)
      end
      if enqueued
        Log.info &.emit("queue_recurring_enqueued", name: task.name, run_at: run_at.to_rfc3339,
          job_id: enqueued.id, duplicate: enqueued.duplicate?)
      end
      enqueued
    end

    private def wake(index : Int32) : Nil
      select
      when @wakes[index].send(nil)
      else
      end
    end

    private def wake_all : Nil
      @wakes.each_index { |index| wake(index) }
    end

    # Claims up to `limit` jobs, reading the group's queues in order.
    private def claim(group : Group, limit : Int32) : Array(Claimed)
      id = process_id || raise "The queue process is not registered"
      claimed = [] of Claimed
      queue_order(group).each do |queue|
        remaining = limit - claimed.size
        break if remaining <= 0
        claimed.concat(claim_from(queue, remaining.to_i64, id))
      end
      claimed
    end

    private def queue_order(group : Group) : Array(String)
      order = group.order
      return order unless order.last? == Group::ALL
      order.pop
      named = @groups.flat_map(&.named).to_set
      others = @store.ready_queues(@db)
      order + others.reject { |queue| named.includes?(queue) }.sort
    end

    private def claim_from(queue : String, limit : Int64, process_id : Int64) : Array(Claimed)
      @store.claim(@db, queue, limit, process_id, Time.utc)
    end

    private def execute(claimed : Claimed) : Nil
      job = Slate.instantiate(claimed.job_name)
      started = Time.instant
      context = Slate.parse_context(claimed.context)
      ::Log.with_context(job_id: claimed.id, job_name: claimed.job_name, attempt: claimed.attempts) do
        if request_id = context["request_id"]?
          ::Log.context.set(request_id: request_id)
        end
        begin
          raise UnknownJobError.new("No job class is named #{claimed.job_name}") unless job
          job = @worker.build_job(job)
          job.__context(claimed.id, claimed.attempts, claimed.queue, claimed.enqueued_at, context)
          current = job
          track(current) do
            @worker.around_perform(current) do
              current.__perform(claimed.arguments)
              nil
            end
          end
        rescue error
          failed(job, claimed, error)
        else
          finished = attempt("finish_job") do
            @store.finish_job(@db, claimed.id, process_id.not_nil!, Time.utc)
          end
          Log.warn &.emit("queue_job_lost", job_id: claimed.id) if finished == 0
          Log.info &.emit("queue_job_finished", duration_ms: (Time.instant - started).total_milliseconds.round(1))
        end
      end
    end

    private def failed(job : Job?, claimed : Claimed, error : Exception) : Nil
      job_class = job.try(&.class)
      now = Time.utc
      status = "failed"
      if error.is_a?(RetryJob)
        run_at = now + error.wait
        attempt("reschedule_job") do
          @store.reschedule_job(@db, claimed.id, process_id.not_nil!, run_at, error.class.name, message(error), now)
        end
        Log.info &.emit("queue_job_retry", run_at: run_at.to_rfc3339, reason: error.message)
        return
      end
      if job_class && !error.is_a?(JSON::ParseException) && !error.is_a?(JSON::SerializableError)
        if job_class.__discard?(error)
          status = "discarded"
        else
          rule = job_class.__retry_rule(error, claimed.attempts)
          if claimed.attempts < (rule ? rule[0] : claimed.max_attempts)
            wait = rule.try(&.[1]) || job_class.backoff(claimed.attempts)
            run_at = now + wait
            attempt("reschedule_job") do
              @store.reschedule_job(@db, claimed.id, process_id.not_nil!, run_at, error.class.name, message(error), now)
            end
            Log.warn(exception: error) { "Job failed, retrying at #{run_at}" }
            return
          end
          return if rule && job && handled_exhaustion?(job, claimed, error)
        end
      end
      attempt("fail_job") do
        @store.fail_job(@db, claimed.id, process_id.not_nil!, status, error.class.name, message(error), now)
      end
      Log.error(exception: error) { "Job #{status}" }
      begin
        @worker.on_failed(job, claimed.job_name, error)
      rescue hook_error
        Log.error(exception: hook_error) { "on_failed raised" }
      end
    end

    # Runs the matching `retry_on` block after the last run; the job then counts as
    # finished. False when there is no block or the block raised.
    private def handled_exhaustion?(job : Job, claimed : Claimed, error : Exception) : Bool
      return false unless job.__retries_exhausted(error, claimed.arguments)
      finished = attempt("finish_job") do
        @store.finish_job(@db, claimed.id, process_id.not_nil!, Time.utc)
      end
      Log.warn &.emit("queue_job_lost", job_id: claimed.id) if finished == 0
      Log.warn(exception: error) { "Job retries exhausted, handled by retry_on" }
      true
    rescue hook_error
      Log.error(exception: hook_error) { "retry_on block raised" }
      false
    end

    private def message(error : Exception) : String
      text = error.message || error.class.name
      text.size > MAX_ERROR_MESSAGE ? text[0, MAX_ERROR_MESSAGE] : text
    end

    private def heartbeat : Nil
      id = process_id || return
      return unless @store.heartbeat(@db, id, Time.utc) == 0
      # Another process took this one for dead and put its jobs back. Jobs still
      # running here can no longer finish them; register again for new jobs.
      Log.warn &.emit("queue_process_expired", process_id: id)
      register
    end

    private def recover_dead_processes : Nil
      before = Time.utc - @dead_after
      @store.dead_processes(@db, before).each do |dead|
        next if dead == process_id
        now = Time.utc
        @db.transaction do |tx|
          c = tx.connection
          # Only the process that deletes the row puts its jobs back.
          next unless @store.delete_dead_process(c, dead, before) == 1
          failed = @store.fail_exhausted_jobs(c, dead, "Slate::ProcessDied",
            "The worker process stopped sending heartbeats", now)
          released = @store.release_running_jobs(c, dead, now)
          Log.warn &.emit("queue_process_dead", process_id: dead, released: released, failed: failed)
        end
      end
    end

    private def promote(due_before : Time) : Int64
      promoted = 0_i64
      loop do
        count = @store.promote_scheduled_jobs(@db, due_before, Time.utc)
        promoted += count
        break if count < BATCH
      end
      @store.notify(@db, Group::ALL) if promoted > 0
      promoted
    end

    private def prune : Nil
      now = Time.utc
      prune("finished", now - @retain_finished)
      prune("failed", now - @retain_failed)
      prune("discarded", now - @retain_failed)
      while @store.prune_batches(@db, now - @retain_failed) >= BATCH
      end
    end

    # Ends sealed batches with no pending job and enqueues their callbacks; marks the
    # first failure for on_death. Every process does this; the conditional updates make
    # each callback run once. Returns how many callbacks were enqueued.
    private def check_batches : Int32
      enqueued = 0
      @store.open_batches(@db).each do |id, callbacks, failed_at|
        enqueued += check_batch(id, callbacks, !failed_at.nil?)
      rescue error
        Log.error(exception: error) { "Checking batch #{id} failed" }
      end
      enqueued
    end

    private def check_batch(id : Int64, stored : String, failure_marked : Bool) : Int32
      # Finished, failed and discarded are final, so counts read here stay true below.
      progress = Batch.progress(@db, id)
      callbacks = Batch::Callbacks.from_json(stored)
      failures = progress.failed + progress.discarded
      enqueued = 0
      if failures > 0 && !failure_marked
        @db.transaction do |tx|
          next unless @store.mark_batch_failed(tx.connection, id, Time.utc) == 1
          callbacks.on_death.try { |job| enqueued += 1 if Slate.enqueue_prepared(tx, job) }
        end
      end
      return enqueued unless progress.done?
      finished = false
      @db.transaction do |tx|
        next unless @store.finish_batch(tx.connection, id, Time.utc) == 1
        finished = true
        if failures == 0
          callbacks.on_success.try { |job| enqueued += 1 if Slate.enqueue_prepared(tx, job) }
        end
        callbacks.on_complete.try { |job| enqueued += 1 if Slate.enqueue_prepared(tx, job) }
      end
      if finished
        Log.info &.emit("queue_batch_finished", batch_id: id, finished: progress.finished, failed: progress.failed,
          discarded: progress.discarded)
      end
      enqueued
    end

    private def prune(status : String, before : Time) : Nil
      while @store.prune_jobs(@db, status, before) >= BATCH
      end
    end

    # Retries a bookkeeping write a few times so a brief database error does not leave
    # a job marked as running by a live process.
    private def attempt(name : String, &)
      3.times do |index|
        return yield
      rescue error
        Log.error(exception: error) { "Queue #{name} failed" }
        sleep (100 * (index + 1)).milliseconds
      end
      nil
    end
  end
end
