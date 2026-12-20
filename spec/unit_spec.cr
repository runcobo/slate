require "spec"
require "../src/slate"

# What needs no database; spec/queue_spec.cr runs jobs on one.
module QueueUnitSpec
  class PlainJob < Slate::Job
    def perform(id : Int64, note : String? = nil)
    end
  end

  class ConfiguredJob < Slate::Job
    queue :mail
    priority -5
    retry 7, backoff: ->(attempt : Int32) { attempt.minutes }
    job_name "mail.deliver"

    def perform
    end
  end

  class GoneError < Exception
  end

  class SlowError < Exception
  end

  class RulesJob < Slate::Job
    discard_on GoneError
    retry_on SlowError, attempts: 9, wait: 3.seconds

    def perform
    end
  end

  class ChildRulesJob < RulesJob
    discard_on KeyError
  end

  class ProcWaitJob < Slate::Job
    retry_on SlowError, attempts: 4, wait: ->(attempt : Int32) { (attempt ** 2).seconds }

    def perform
    end
  end

  class KeyedJob < Slate::Job
    unique key: ->(user_id : Int64) { "user:#{user_id}" }

    def perform(user_id : Int64, note : String)
    end
  end

  class WholeJob < Slate::Job
    unique

    def perform(label : String)
    end
  end
end

describe Slate::Job do
  it "has defaults and class settings" do
    QueueUnitSpec::PlainJob.job_name.should eq("QueueUnitSpec::PlainJob")
    QueueUnitSpec::PlainJob.queue_name.should eq("default")
    QueueUnitSpec::PlainJob.priority.should eq(0)
    QueueUnitSpec::PlainJob.max_attempts.should eq(4)
    QueueUnitSpec::ConfiguredJob.job_name.should eq("mail.deliver")
    QueueUnitSpec::ConfiguredJob.queue_name.should eq("mail")
    QueueUnitSpec::ConfiguredJob.priority.should eq(-5)
    QueueUnitSpec::ConfiguredJob.max_attempts.should eq(8)
    QueueUnitSpec::ConfiguredJob.backoff(2).should eq(2.minutes)
  end

  it "backs off exponentially with jitter, up to an hour" do
    first = QueueUnitSpec::PlainJob.backoff(1)
    first.should be >= 15.seconds
    first.should be <= 18.75.seconds
    QueueUnitSpec::PlainJob.backoff(30).should be <= 75.minutes
  end

  it "keeps arguments typed, with defaults for fields missing from stored jobs" do
    arguments = QueueUnitSpec::PlainJob.arguments(id: 3_i64)
    arguments.to_json.should eq(%({"id":3}))
    QueueUnitSpec::PlainJob::Arguments.from_json(%({"id":3})).should eq(arguments)
  end

  it "chains discard_on and retry_on through subclasses" do
    QueueUnitSpec::RulesJob.__discard?(QueueUnitSpec::GoneError.new).should be_true
    QueueUnitSpec::RulesJob.__discard?(KeyError.new).should be_false
    QueueUnitSpec::ChildRulesJob.__discard?(KeyError.new).should be_true
    QueueUnitSpec::ChildRulesJob.__discard?(QueueUnitSpec::GoneError.new).should be_true
    QueueUnitSpec::ChildRulesJob.__retry_rule(QueueUnitSpec::SlowError.new, 1).should eq({9, 3.seconds})
    QueueUnitSpec::ChildRulesJob.__retry_rule(Exception.new, 1).should be_nil
    QueueUnitSpec::ProcWaitJob.__retry_rule(QueueUnitSpec::SlowError.new, 3).should eq({4, 9.seconds})
  end

  it "asks for another run with retry_job, keeping the cause" do
    cause = ArgumentError.new("busy")
    error = expect_raises(Slate::RetryJob, "later") do
      QueueUnitSpec::PlainJob.new.retry_job(5.seconds, "later", cause: cause)
    end
    error.wait.should eq(5.seconds)
    error.cause.should be(cause)
  end

  it "derives unique keys from the arguments" do
    QueueUnitSpec::PlainJob.__unique_key(%({"id":1})).should be_nil
    QueueUnitSpec::KeyedJob.__unique_key(QueueUnitSpec::KeyedJob.arguments(user_id: 7, note: "a").to_json).should eq("user:7")
    key = QueueUnitSpec::WholeJob.__unique_key(%({"label":"x"})).not_nil!
    key.size.should eq(64)
    QueueUnitSpec::WholeJob.__unique_key(%({"label":"y"})).should_not eq(key)
    QueueUnitSpec::KeyedJob.set(unique: false).set(queue: :other).options.unique.should be_false
  end

  it "prepares jobs for later with typed arguments" do
    prepared = QueueUnitSpec::PlainJob.set(queue: :later, priority: 2).prepare(id: 5_i64)
    prepared.job_name.should eq("QueueUnitSpec::PlainJob")
    prepared.arguments.should eq(QueueUnitSpec::PlainJob.arguments(id: 5_i64).to_json)
    {prepared.queue, prepared.priority}.should eq({"later", 2})
    QueueUnitSpec::ConfiguredJob.prepare.queue.should be_nil
    Slate::Prepared.from_json(prepared.to_json).arguments.should eq(prepared.arguments)
    Slate.job_class("mail.deliver").should eq(QueueUnitSpec::ConfiguredJob)
    Slate.job_class("nope").should be_nil
  end

  it "finds job classes by stored name" do
    Slate.instantiate("mail.deliver").should be_a(QueueUnitSpec::ConfiguredJob)
    Slate.instantiate("QueueUnitSpec::ConfiguredJob").should be_nil
  end
end

describe Slate::Group do
  it "orders strict lists as given and weighted queues by weight" do
    Slate::Group.new("main", 1, [:urgent, :default, :*]).order.should eq(["urgent", "default", "*"])
    Slate::Group.new("main", 1, nil).order.should eq(["*"])
    group = Slate::Group.new("main", 1, {urgent: 9, low: 1})
    firsts = Array.new(400) { group.order(Random.new(rand(Int32::MAX))).first }
    firsts.count("urgent").should be > 300
    group.order.sort.should eq(["low", "urgent"])
  end

  it "reads SLATE_QUEUES" do
    Slate::Group.parse_text("urgent, default,*").should eq(["urgent", "default", "*"])
    Slate::Group.parse_text("urgent:3,default:1").should eq({"urgent" => 3, "default" => 1})
    expect_raises(ArgumentError, /mixes weights/) { Slate::Group.parse_text("a:1,b") }
    expect_raises(ArgumentError, /invalid weight/) { Slate::Group.parse_text("a:x") }
  end

  it "rejects invalid groups" do
    expect_raises(ArgumentError, /must come last/) { Slate::Group.new("main", 1, [:*, :a]) }
    expect_raises(ArgumentError, /twice/) { Slate::Group.new("main", 1, [:a, :a]) }
    expect_raises(ArgumentError, /positive/) { Slate::Group.new("main", 1, {a: 0}) }
    expect_raises(ArgumentError, /concurrency/) { Slate::Group.new("main", 0, [:a]) }
    main = Slate::Group.new("main", 1, [:a, :*])
    expect_raises(ArgumentError, /more than one place/) do
      Slate.check_groups([main, Slate::Group.new("serial", 1, [:a])])
    end
    expect_raises(ArgumentError, /only allowed in the main/) do
      Slate.check_groups([Slate::Group.new("main", 1, [:a]), Slate::Group.new("x", 1, [:*])])
    end
  end
end

describe Slate::Schedule do
  it "runs every interval at multiples counted from the epoch" do
    schedule = Slate::Schedule::Every.new(30.minutes)
    schedule.next_after(Time.utc(2026, 12, 19, 10, 0, 0)).should eq(Time.utc(2026, 12, 19, 10, 30, 0))
    schedule.next_after(Time.utc(2026, 12, 19, 10, 29, 59)).should eq(Time.utc(2026, 12, 19, 10, 30, 0))
    expect_raises(ArgumentError, "at least a second") { Slate::Schedule::Every.new(10.milliseconds) }
  end

  it "reads cron fields" do
    at = Time.utc(2026, 12, 19, 10, 7, 30) # a Saturday
    cron = ->(expression : String) { Slate::Schedule::Cron.new(expression).next_after(at) }
    cron.call("* * * * *").should eq(Time.utc(2026, 12, 19, 10, 8))
    cron.call("*/15 * * * *").should eq(Time.utc(2026, 12, 19, 10, 15))
    cron.call("5,40 9-11 * * *").should eq(Time.utc(2026, 12, 19, 10, 40))
    cron.call("0 3 * * *").should eq(Time.utc(2026, 12, 20, 3, 0))
    cron.call("0 8 * * mon-fri").should eq(Time.utc(2026, 12, 21, 8, 0))
    cron.call("0 0 1 jan *").should eq(Time.utc(2027, 1, 1, 0, 0))
    cron.call("0 0 * * 7").should eq(Time.utc(2026, 12, 20, 0, 0))
    # Both day fields restricted: either one matches, as in cron.
    cron.call("0 0 25 * sun").should eq(Time.utc(2026, 12, 20, 0, 0))
  end

  it "reads cron times in a time zone" do
    shanghai = Time::Location.load("Asia/Shanghai")
    schedule = Slate::Schedule::Cron.new("0 8 * * *", shanghai)
    schedule.next_after(Time.utc(2026, 12, 19, 1, 0)).should eq(Time.utc(2026, 12, 20, 0, 0))
  end

  it "rejects invalid cron expressions" do
    expect_raises(ArgumentError, "five fields") { Slate::Schedule::Cron.new("* * *") }
    expect_raises(ArgumentError, "Invalid cron field") { Slate::Schedule::Cron.new("60 * * * *") }
    expect_raises(ArgumentError, "Invalid cron field") { Slate::Schedule::Cron.new("*/0 * * * *") }
    expect_raises(ArgumentError, "never matches") do
      Slate::Schedule::Cron.new("0 0 30 feb *").next_after(Time.utc)
    end
  end
end

describe Slate::Setup do
  it "adds recurring jobs with typed arguments" do
    setup = Slate::Setup.new
    setup.recurring :cleanup, QueueUnitSpec::PlainJob, every: 10.minutes, args: {id: 3_i64}, queue: :low
    setup.recurring "digest", QueueUnitSpec::ConfiguredJob, cron: "0 8 * * *", timezone: "Asia/Shanghai"
    task = setup.recurring.first
    task.name.should eq("cleanup")
    task.arguments.should eq(QueueUnitSpec::PlainJob.arguments(id: 3_i64).to_json)
    task.options.queue.should eq("low")
    setup.recurring.last.schedule.to_s.should eq("cron 0 8 * * * Asia/Shanghai")
    expect_raises(ArgumentError, "defined twice") { setup.recurring "digest", QueueUnitSpec::ConfiguredJob, every: 1.minute }
    expect_raises(ArgumentError, "not both") { setup.recurring "x", QueueUnitSpec::ConfiguredJob, every: 1.minute, cron: "* * * * *" }
    expect_raises(ArgumentError, "give every or cron") { setup.recurring "y", QueueUnitSpec::ConfiguredJob }
    expect_raises(ArgumentError, "timezone needs cron") do
      setup.recurring "z", QueueUnitSpec::ConfiguredJob, every: 1.minute, timezone: "UTC"
    end
  end
end

describe "Slate.parse_context" do
  it "reads a stored context and treats a missing or broken one as empty" do
    Slate.parse_context(%({"request_id":"r1","locale":"en"})).should eq({"request_id" => "r1", "locale" => "en"})
    Slate.parse_context(nil).should be_empty
    Slate.parse_context("not json").should be_empty
    Slate.parse_context(%({"count":1})).should be_empty
  end
end
