require "./spec_helper"

# Jobs used only by these specs.
module QueueSpec
  class_property log = [] of String
  class_property locale : String? = nil

  abstract class BaseJob < Slate::Job
    getter! prefix : String

    def inject(@prefix : String) : self
      self
    end
  end

  class Worker < Slate::Worker
    getter failures = [] of String

    def build_job(job : Slate::Job) : Slate::Job
      job.is_a?(BaseJob) ? job.inject("injected") : job
    end

    def on_failed(job : Slate::Job?, job_name : String, error : Exception) : Nil
      @failures << "#{job_name}:#{error.class.name}"
    end

    def around_perform(job : Slate::Job, & : -> Nil) : Nil
      QueueSpec.log << "around:#{job.class.job_name}" if job.is_a?(RetryLaterJob)
      yield
    end

    def on_shutdown : Nil
      QueueSpec.log << "shutdown"
    end
  end

  class RecordJob < BaseJob
    queue :default

    def perform(label : String, count : Int64 = 1_i64, tags : Array(String) = [] of String)
      QueueSpec.log << "#{prefix}:#{label}:#{count}:#{tags.join('|')}:#{attempt}"
    end
  end

  class ContextJob < Slate::Job
    def perform(label : String)
      logged = ::Log.context.metadata[:request_id]?.try(&.as_s?)
      QueueSpec.log << "#{label}:#{context["request_id"]?}:#{context["locale"]?}:#{logged}"
    end
  end

  class UrgentJob < Slate::Job
    queue :urgent

    def perform(label : String)
      QueueSpec.log << "urgent:#{label}"
    end
  end

  class FlakyError < Exception
  end

  class FlakyJob < Slate::Job
    retry 2, backoff: ->(attempt : Int32) { 0.seconds }

    def perform(label : String)
      QueueSpec.log << "flaky:#{label}:#{attempt}"
      raise FlakyError.new("boom #{attempt}")
    end
  end

  class GoneError < Exception
  end

  class DiscardJob < Slate::Job
    discard_on GoneError

    def perform
      raise GoneError.new("gone")
    end
  end

  class RetryOnJob < Slate::Job
    retry 0
    retry_on FlakyError, attempts: 3, wait: 0.seconds

    def perform
      QueueSpec.log << "retry_on:#{attempt}"
      raise FlakyError.new("again")
    end
  end

  class RetryOnBlockJob < Slate::Job
    retry 0
    retry_on FlakyError, attempts: 2, wait: ->(attempt : Int32) { 0.seconds } do |error, arguments|
      QueueSpec.log << "exhausted:#{error.message}:#{arguments.label}:#{attempt}"
    end

    def perform(label : String)
      QueueSpec.log << "retry_on_block:#{attempt}"
      raise FlakyError.new("again")
    end
  end

  class RaisingBlockJob < Slate::Job
    retry 0
    retry_on FlakyError, attempts: 1 do
      raise ArgumentError.new("block failed")
    end

    def perform
      raise FlakyError.new("original")
    end
  end

  class SlowJob < Slate::Job
    def perform(seconds : Float64)
      sleep seconds.seconds
      QueueSpec.log << "slow:done"
    end

    def on_interrupted : Nil
      QueueSpec.log << "interrupted:#{job_id > 0}"
    end
  end

  class RetryLaterJob < Slate::Job
    retry 0

    def perform
      QueueSpec.log << "retry_later:#{attempt}"
      retry_job(0.seconds, "not yet") if attempt < 3
    end
  end

  class UniqueJob < Slate::Job
    unique key: ->(user_id : Int64) { "user:#{user_id}" }

    def perform(user_id : Int64, note : String)
      QueueSpec.log << "unique:#{user_id}:#{note}"
    end
  end

  class ItemJob < Slate::Job
    retry 0

    def perform(label : String, fail : Bool = false)
      QueueSpec.log << "item:#{label}"
      raise ArgumentError.new("item #{label}") if fail
    end
  end

  class RenamedJob < Slate::Job
    job_name "queue_spec.renamed"

    def perform
      QueueSpec.log << "renamed"
    end
  end
end

private def job_rows
  rows = [] of {String, String, Int64, String}
  TEST_DB.query_each("SELECT job_name, status, attempts, coalesce(error_class, '') FROM slate_jobs ORDER BY id") do |rs|
    rows << {rs.read(String), rs.read(String), rs.read(Int64), rs.read(String)}
  end
  rows
end

private def wait_until(timeout : Time::Span = 5.seconds, &) : Nil
  deadline = Time.instant + timeout
  until yield
    raise "Timed out waiting" if Time.instant > deadline
    sleep 10.milliseconds
  end
end

# Placeholder for hand-written SQL: PostgreSQL numbers them, MySQL and SQLite use ?.
PH = TEST_ENGINE.postgresql? ? "$1" : "?"

Slate.capture_context { |context| QueueSpec.locale.try { |locale| context["locale"] = locale } }

describe "Slate" do
  before_each do
    TEST_DB.exec "DELETE FROM slate_jobs"
    TEST_DB.exec "DELETE FROM slate_processes"
    TEST_DB.exec "DELETE FROM slate_recurring_tasks"
    TEST_DB.exec "DELETE FROM slate_batches"
    QueueSpec.log.clear
  end

  it "stores a job with the caller's transaction and runs it with typed arguments" do
    TEST_DB.transaction do |tx|
      QueueSpec::RecordJob.enqueue(tx, label: "kept", count: 2, tags: ["a", "b"])
    end
    begin
      TEST_DB.transaction do |tx|
        QueueSpec::RecordJob.enqueue(tx, label: "rolled back")
        raise "rollback"
      end
    rescue
    end

    Slate::Testing.perform_enqueued(TEST_DB, QueueSpec::Worker.new).should eq(1)
    QueueSpec.log.should eq(["injected:kept:2:a|b:1"])
    job_rows.should eq([{"QueueSpec::RecordJob", "finished", 1_i64, ""}])
  end

  it "carries the request ID and captured values from enqueue to the run" do
    QueueSpec.locale = "zh-CN"
    ::Log.with_context(request_id: "req-1") { QueueSpec::ContextJob.enqueue(TEST_DB, label: "request") }
    QueueSpec.locale = nil
    QueueSpec::ContextJob.enqueue(TEST_DB, label: "script")
    TEST_DB.scalar("SELECT context FROM slate_jobs WHERE arguments LIKE '%script%'").should be_nil

    Slate::Testing.perform_enqueued(TEST_DB, QueueSpec::Worker.new).should eq(2)
    QueueSpec.log.sort.should eq(["request:req-1:zh-CN:req-1", "script:::"])
    ::Log.context.metadata[:request_id]?.should be_nil
  end

  it "captures enqueued jobs with typed arguments" do
    Slate::Testing.capture do |jobs|
      QueueSpec::RecordJob.enqueue(TEST_DB, label: "x")
      QueueSpec::RecordJob.enqueue_all(TEST_DB) do |bulk|
        bulk.add(label: "y", count: 3)
        bulk.add(label: "z", tags: ["t"])
      end
      jobs.size.should eq(3)
      jobs.enqueued?(QueueSpec::RecordJob.arguments(label: "y", count: 3)).should be_true
      jobs.enqueued?(QueueSpec::RecordJob.arguments(label: "y")).should be_false
      jobs.of(QueueSpec::RecordJob).map(&.label).should eq(["x", "y", "z"])
    end
  end

  it "keeps a scheduled job until it is due" do
    enqueued = QueueSpec::RecordJob.set(wait: 1.hour, priority: 3).enqueue(TEST_DB, label: "later")
    enqueued.run_at.should be > Time.utc + 59.minutes
    Slate::Testing.perform_enqueued(TEST_DB, QueueSpec::Worker.new).should eq(0)
    job_rows.first[1].should eq("scheduled")
    Slate::Testing.perform_enqueued(TEST_DB, QueueSpec::Worker.new, include_scheduled: true).should eq(1)
    QueueSpec.log.should eq(["injected:later:1::1"])
  end

  it "retries with backoff, then fails and calls on_failed" do
    worker = QueueSpec::Worker.new
    QueueSpec::FlakyJob.enqueue(TEST_DB, label: "f")
    Slate::Testing.perform_enqueued(TEST_DB, worker, include_scheduled: true).should eq(3)
    QueueSpec.log.should eq(["flaky:f:1", "flaky:f:2", "flaky:f:3"])
    job_rows.should eq([{"QueueSpec::FlakyJob", "failed", 3_i64, "QueueSpec::FlakyError"}])
    worker.failures.should eq(["QueueSpec::FlakyJob:QueueSpec::FlakyError"])
  end

  it "discards errors listed in discard_on and uses retry_on attempts" do
    QueueSpec::DiscardJob.enqueue(TEST_DB)
    QueueSpec::RetryOnJob.enqueue(TEST_DB)
    Slate::Testing.perform_enqueued(TEST_DB, QueueSpec::Worker.new, include_scheduled: true)
    QueueSpec.log.should eq(["retry_on:1", "retry_on:2", "retry_on:3"])
    job_rows.should eq([
      {"QueueSpec::DiscardJob", "discarded", 1_i64, "QueueSpec::GoneError"},
      {"QueueSpec::RetryOnJob", "failed", 3_i64, "QueueSpec::FlakyError"},
    ])
  end

  it "runs the retry_on block after the last run and finishes the job" do
    worker = QueueSpec::Worker.new
    QueueSpec::RetryOnBlockJob.enqueue(TEST_DB, label: "r")
    Slate::Testing.perform_enqueued(TEST_DB, worker, include_scheduled: true)
    QueueSpec.log.should eq(["retry_on_block:1", "retry_on_block:2", "exhausted:again:r:2"])
    job_rows.map { |row| {row[0], row[1], row[2]} }.should eq([{"QueueSpec::RetryOnBlockJob", "finished", 2_i64}])
    worker.failures.should be_empty
  end

  it "fails with the original error when the retry_on block raises" do
    worker = QueueSpec::Worker.new
    QueueSpec::RaisingBlockJob.enqueue(TEST_DB)
    Slate::Testing.perform_enqueued(TEST_DB, worker, include_scheduled: true)
    job_rows.should eq([{"QueueSpec::RaisingBlockJob", "failed", 1_i64, "QueueSpec::FlakyError"}])
    worker.failures.should eq(["QueueSpec::RaisingBlockJob:QueueSpec::FlakyError"])
  end

  it "runs a job again when it calls retry_job, through around_perform" do
    worker = QueueSpec::Worker.new
    QueueSpec::RetryLaterJob.enqueue(TEST_DB)
    Slate::Testing.perform_enqueued(TEST_DB, worker, include_scheduled: true).should eq(3)
    QueueSpec.log.should eq([
      "around:QueueSpec::RetryLaterJob", "retry_later:1",
      "around:QueueSpec::RetryLaterJob", "retry_later:2",
      "around:QueueSpec::RetryLaterJob", "retry_later:3",
    ])
    job_rows.should eq([{"QueueSpec::RetryLaterJob", "finished", 3_i64, "Slate::RetryJob"}])
    worker.failures.should be_empty
  end

  it "runs only the given job classes, up to a limit, leaving the rest as they were" do
    QueueSpec::RecordJob.enqueue(TEST_DB, label: "a")
    QueueSpec::RecordJob.enqueue(TEST_DB, label: "b")
    QueueSpec::UrgentJob.enqueue(TEST_DB, label: "u")
    worker = QueueSpec::Worker.new
    Slate::Testing.perform_enqueued(TEST_DB, worker, only: [QueueSpec::UrgentJob]).should eq(1)
    job_rows.map { |row| {row[1], row[2]} }.should eq([{"ready", 0_i64}, {"ready", 0_i64}, {"finished", 1_i64}])
    Slate::Testing.perform_enqueued(TEST_DB, worker, limit: 1).should eq(1)
    Slate::Testing.perform_enqueued(TEST_DB, worker).should eq(1)
    QueueSpec.log.should eq(["urgent:u", "injected:a:1::1", "injected:b:1::1"])
  end

  it "fails jobs whose name no class answers to, and runs renamed jobs by their stored name" do
    Slate::Store.for(TEST_DB).enqueue(TEST_DB, "Missing::Job", "default", 0_i64, "{}", "ready", Time.utc,
      4_i64, nil, nil, Time.utc)
    QueueSpec::RenamedJob.enqueue(TEST_DB)
    Slate::Testing.perform_enqueued(TEST_DB)
    QueueSpec.log.should eq(["renamed"])
    job_rows.should eq([
      {"Missing::Job", "failed", 1_i64, "Slate::UnknownJobError"},
      {"queue_spec.renamed", "finished", 1_i64, ""},
    ])
  end

  it "keeps one unique job per key until it finishes" do
    first = QueueSpec::UniqueJob.enqueue(TEST_DB, user_id: 1_i64, note: "a")
    first.duplicate?.should be_false
    # A duplicate inside a transaction leaves the transaction usable.
    TEST_DB.transaction do |tx|
      again = QueueSpec::UniqueJob.set(wait: 1.hour).enqueue(tx, user_id: 1_i64, note: "b")
      again.duplicate?.should be_true
      again.id.should eq(first.id)
      QueueSpec::RecordJob.enqueue(tx, label: "same transaction")
    end
    QueueSpec::UniqueJob.enqueue(TEST_DB, user_id: 2_i64, note: "c").duplicate?.should be_false
    QueueSpec::UniqueJob.set(unique: false).enqueue(TEST_DB, user_id: 1_i64, note: "d").duplicate?.should be_false

    Slate::Testing.perform_enqueued(TEST_DB, QueueSpec::Worker.new).should eq(4)
    QueueSpec.log.sort.should eq(["injected:same transaction:1::1", "unique:1:a", "unique:1:d", "unique:2:c"])
    QueueSpec::UniqueJob.enqueue(TEST_DB, user_id: 1_i64, note: "e").duplicate?.should be_false
  end

  it "enqueues each recurring run once across runners" do
    runners = Array.new(2) do
      Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, poll_interval: 20.milliseconds,
        trap_signals: false, env: {} of String => String) do |setup|
        setup.recurring "tick", QueueSpec::RecordJob, every: 1.second, args: {label: "tick"}
      end
    end
    run_at = Time.utc(2026, 12, 19, 10, 0, 0)
    runners[0].enqueue_recurring("tick", run_at).should_not be_nil
    runners[1].enqueue_recurring("tick", run_at).should be_nil
    runners[1].enqueue_recurring("tick", run_at - 1.second).should be_nil
    runners[1].enqueue_recurring("tick", run_at + 1.second).should_not be_nil
    job_rows.size.should eq(2)

    TEST_DB.exec "DELETE FROM slate_jobs"
    TEST_DB.exec "DELETE FROM slate_recurring_tasks"
    runners.each(&.start)
    begin
      wait_until { QueueSpec.log.count("injected:tick:1::1") >= 2 }
    ensure
      runners.each(&.shutdown)
    end
    runs = job_rows.size
    TEST_DB.scalar("SELECT count(DISTINCT run_at) FROM slate_jobs").should eq(runs)
    disabled = Slate.runner(TEST_DB, trap_signals: false, env: {"SLATE_RECURRING" => "false"}) do |setup|
      setup.recurring "tick", QueueSpec::RecordJob, every: 1.second, args: {label: "tick"}
    end
    expect_raises(ArgumentError, "No recurring job is named tick") { disabled.enqueue_recurring("tick", Time.utc) }
  end

  it "runs batch callbacks once its sealed jobs end" do
    worker = QueueSpec::Worker.new
    success = QueueSpec::RecordJob.prepare(label: "success")
    complete = QueueSpec::RecordJob.set(queue: :urgent).prepare(label: "complete")
    death = QueueSpec::RecordJob.prepare(label: "death")
    batch = Slate::Batch.create(TEST_DB, description: "ok", on_success: success, on_complete: complete,
      on_death: death) do |batch|
      QueueSpec::ItemJob.set(batch: batch).enqueue(TEST_DB, label: "a")
      QueueSpec::ItemJob.set(batch: batch).enqueue_all(TEST_DB) { |bulk| bulk.add(label: "b") }
      # Not sealed yet: the jobs run, the callbacks wait.
      Slate::Testing.perform_enqueued(TEST_DB, worker).should eq(2)
      batch.progress(TEST_DB).done?.should be_true
    end
    QueueSpec.log.should eq(["item:a", "item:b"])
    Slate::Testing.perform_enqueued(TEST_DB, worker).should eq(2)
    QueueSpec.log.skip(2).sort.should eq(["injected:complete:1::1", "injected:success:1::1"])
    batch.progress(TEST_DB).should eq(Slate::Batch::Progress.new(0, 2, 0, 0))
    Slate::Testing.perform_enqueued(TEST_DB, worker).should eq(0)

    QueueSpec.log.clear
    failing = nil
    TEST_DB.transaction do |tx|
      failing = Slate::Batch.create(tx, on_success: success, on_complete: complete, on_death: death) do |batch|
        QueueSpec::ItemJob.set(batch: batch).enqueue(tx, label: "c", fail: true)
        QueueSpec::ItemJob.set(batch: batch, wait: 1.hour).enqueue(tx, label: "d")
      end
    end
    Slate::Testing.perform_enqueued(TEST_DB, worker).should eq(2)
    QueueSpec.log.should eq(["item:c", "injected:death:1::1"])
    Slate::Testing.perform_enqueued(TEST_DB, worker, include_scheduled: true).should eq(2)
    QueueSpec.log.skip(2).should eq(["item:d", "injected:complete:1::1"])
    Slate::Batch.progress(TEST_DB, failing.not_nil!.id).should eq(Slate::Batch::Progress.new(0, 1, 1, 0))
    worker.failures.should eq(["QueueSpec::ItemJob:ArgumentError"])
  end

  it "keeps no batch when its transaction rolls back" do
    expect_raises(Exception, "rollback") do
      TEST_DB.transaction do |tx|
        Slate::Batch.create(tx) do |batch|
          QueueSpec::ItemJob.set(batch: batch).enqueue(tx, label: "x")
        end
        raise "rollback"
      end
    end
    TEST_DB.scalar("SELECT count(*) FROM slate_batches").should eq(0)
    job_rows.should be_empty
  end

  it "finishes a batch once across runners" do
    Slate::Batch.create(TEST_DB, on_complete: QueueSpec::RecordJob.prepare(label: "complete")) do |batch|
      QueueSpec::ItemJob.set(batch: batch).enqueue_all(TEST_DB) do |bulk|
        20.times { |index| bulk.add(label: "i#{index}") }
      end
    end
    runners = Array.new(3) do
      Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, concurrency: 4, poll_interval: 10.milliseconds,
        trap_signals: false, env: {} of String => String)
    end
    runners.each(&.start)
    begin
      wait_until(10.seconds) { QueueSpec.log.includes?("injected:complete:1::1") }
      sleep 200.milliseconds
    ensure
      runners.each(&.shutdown)
    end
    QueueSpec.log.count("injected:complete:1::1").should eq(1)
    QueueSpec.log.count(&.starts_with?("item:")).should eq(20)
  end

  it "reads queues in strict order, then priority" do
    QueueSpec::RecordJob.set(priority: 5).enqueue(TEST_DB, label: "low priority")
    QueueSpec::RecordJob.set(priority: -1).enqueue(TEST_DB, label: "high priority")
    QueueSpec::UrgentJob.enqueue(TEST_DB, label: "u")
    runner = Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, concurrency: 1,
      queues: [:urgent, :default], trap_signals: false, env: {} of String => String)
    runner.drain.should eq(3)
    QueueSpec.log.should eq(["urgent:u", "injected:high priority:1::1", "injected:low priority:1::1"])
  end

  if TEST_ENGINE.postgresql?
    it "wakes a running worker through LISTEN without waiting for the poll" do
      runner = Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, concurrency: 2, queues: [:*],
        listen_url: DATABASE_URL, poll_interval: 30.seconds, trap_signals: false, env: {} of String => String)
      runner.start
      begin
        sleep 100.milliseconds
        started = Time.instant
        QueueSpec::UrgentJob.enqueue(TEST_DB, label: "now")
        wait_until(3.seconds) { QueueSpec.log.includes?("urgent:now") }
        (Time.instant - started).should be < 2.seconds
      ensure
        runner.shutdown
      end
      TEST_DB.scalar("SELECT count(*) FROM slate_processes").should eq(0)
    end
  end

  it "runs each job once when several runners claim at the same time" do
    QueueSpec::RecordJob.enqueue_all(TEST_DB) do |bulk|
      60.times { |index| bulk.add(label: "j#{index}") }
    end
    runners = Array.new(3) do
      Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, concurrency: 4, poll_interval: 10.milliseconds,
        trap_signals: false, env: {} of String => String)
    end
    runners.each(&.start)
    begin
      wait_until(10.seconds) { QueueSpec.log.count(&.starts_with?("injected")) >= 60 }
      sleep 100.milliseconds
    ensure
      runners.each(&.shutdown)
    end
    runs = QueueSpec.log.reject("shutdown")
    runs.size.should eq(60)
    runs.uniq.size.should eq(60)
    job_rows.all? { |row| row[1] == "finished" && row[2] == 1 }.should be_true
  end

  it "puts back unfinished jobs at shutdown without counting the run" do
    runner = Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, concurrency: 1, poll_interval: 50.milliseconds,
      shutdown_timeout: 100.milliseconds, trap_signals: false, env: {} of String => String)
    QueueSpec::SlowJob.enqueue(TEST_DB, seconds: 2.0)
    runner.start
    wait_until { job_rows.first[1] == "running" }
    runner.shutdown
    job_rows.should eq([{"QueueSpec::SlowJob", "ready", 0_i64, ""}])
    QueueSpec.log.should eq(["interrupted:true", "shutdown"])
  end

  it "leaves no job running when it stops while claiming" do
    20.times do
      runner = Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, poll_interval: 5.milliseconds,
        trap_signals: false, env: {} of String => String)
      QueueSpec::RecordJob.enqueue(TEST_DB, label: "claimed")
      runner.start
      # The row changes before the claim returns to the runner.
      until job_rows.last[1] != "ready"
        Fiber.yield
      end
      runner.shutdown
      job_rows.last[1].should_not eq("running")
    end
  end

  it "puts back the jobs of a dead process and fails the ones out of attempts" do
    old = Time.utc - 1.hour
    store = Slate::Store.for(TEST_DB)
    dead = store.register_process(TEST_DB, "gone", 1_i64, "{}", old)
    [4_i64, 1_i64].each do |max_attempts|
      store.enqueue(TEST_DB, "QueueSpec::RenamedJob", "default", 0_i64, "{}", "ready", old, max_attempts, nil, nil, old)
    end
    TEST_DB.exec "UPDATE slate_jobs SET status = 'running', attempts = 1, claimed_by = #{PH}", dead
    runner = Slate.runner(TEST_DB, concurrency: 1, queues: ["nothing"], heartbeat_interval: 50.milliseconds,
      dead_after: 1.minute, trap_signals: false, env: {} of String => String)
    runner.start
    begin
      wait_until { TEST_DB.scalar("SELECT count(*) FROM slate_processes WHERE id = #{PH}", dead) == 0 }
      wait_until { job_rows.none? { |row| row[1] == "running" } }
    ensure
      runner.shutdown
    end
    job_rows.map { |row| {row[1], row[3]} }.should eq([{"ready", ""}, {"failed", "Slate::ProcessDied"}])
  end

  it "makes due scheduled jobs ready and deletes old finished jobs" do
    QueueSpec::RecordJob.set(wait: 50.milliseconds).enqueue(TEST_DB, label: "soon")
    Slate::Store.for(TEST_DB).enqueue(TEST_DB, "QueueSpec::RenamedJob", "default", 0_i64, "{}", "ready", Time.utc,
      1_i64, nil, nil, Time.utc)
    TEST_DB.exec "UPDATE slate_jobs SET status = 'finished', finished_at = #{PH} WHERE job_name = 'QueueSpec::RenamedJob'", Time.utc - 2.hours
    runner = Slate.runner(TEST_DB, worker: QueueSpec::Worker.new, poll_interval: 20.milliseconds,
      heartbeat_interval: 50.milliseconds, trap_signals: false, env: {} of String => String)
    runner.start
    begin
      wait_until { QueueSpec.log.includes?("injected:soon:1::1") }
      wait_until { job_rows.none? { |row| row[0] == "QueueSpec::RenamedJob" } }
    ensure
      runner.shutdown
    end
  end

  it "applies environment overrides and rejects invalid groups" do
    runner = Slate.runner(TEST_DB, concurrency: 1, trap_signals: false,
      env: {"SLATE_QUEUES" => "urgent:3,default:1", "SLATE_CONCURRENCY" => "4"})
    runner.should be_a(Slate::Runner)
    expect_raises(ArgumentError, /more than one place/) do
      Slate.runner(TEST_DB, queues: [:a, :*], trap_signals: false, env: {} of String => String) do |setup|
        setup.group "serial", concurrency: 1, queues: [:a]
      end
    end
    expect_raises(ArgumentError, /must come last/) do
      Slate.runner(TEST_DB, queues: [:*, :a], trap_signals: false, env: {} of String => String)
    end
    expect_raises(ArgumentError, /mixes weights/) do
      Slate.runner(TEST_DB, trap_signals: false, env: {"SLATE_QUEUES" => "a:1,b"})
    end
  end
end
