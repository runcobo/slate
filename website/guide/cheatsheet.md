---
description: Slate on one page — jobs, enqueueing, retries, batches, schedules, workers, tests and commands.
outline: [2, 2]
---

# Cheat Sheet

For when you know what you want and forgot how to write it. Each section links to its guide.

## A job

```crystal
class SendReceiptJob < Slate::Job
  queue :mail                                 # default: default
  priority 0                                  # lower runs first
  retry 5, backoff: ->(attempt : Int32) { (attempt * 30).seconds }
  discard_on ArgumentError                    # don't try again
  retry_on IO::Error, attempts: 10, wait: 1.minute
  unique key: ->(order_id : Int64) { "order:#{order_id}" }
  job_name "ReceiptJob"                       # after renaming the class

  def perform(order_id : Int64, email : String, copy : Bool = false)
    retry_job(30.seconds, "not ready") if attempt < 3
  end
end
```

In `perform`: `attempt`, `job_id`, `queue_name`, `enqueued_at`, `context`. [Jobs](/guide/jobs) · [Retries](/guide/retries) · [Unique](/guide/unique)

## Enqueue

```crystal
SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")
SendReceiptJob.set(wait: 10.minutes).enqueue(db, order_id: 1, email: "ada@example.com")
SendReceiptJob.set(at: Time.utc(2027, 1, 1), queue: :bulk, priority: 5, unique: false)
  .enqueue(db, order_id: 1, email: "ada@example.com")

SendReceiptJob.enqueue_all(db) do |bulk|
  bulk.add(order_id: 1, email: "ada@example.com")
  bulk.add(order_id: 2, email: "grace@example.com")
end

db.transaction do |tx|
  SendReceiptJob.enqueue(tx, order_id: 1, email: "ada@example.com")   # tx, not db
end
```

[Enqueueing](/guide/enqueueing)

## A batch

```crystal
batch = Slate::Batch.create(db, on_success: ReportJob.prepare(name: "import")) do |batch|
  SendReceiptJob.set(batch: batch).enqueue(db, order_id: 1, email: "ada@example.com")
end
batch.progress(db).done?
```

Callbacks: `on_success`, `on_complete`, `on_death`. [Batches](/guide/batches)

## A worker

```crystal
Slate.run(db, worker: AppWorker.new, concurrency: 10, queues: [:mail, :*],
  listen_url: ENV["DATABASE_URL"]) do |setup|
  setup.group "reports", concurrency: 1, queues: [:reports]
  setup.recurring "stats", ReportJob, every: 10.minutes, args: {name: "stats"}
  setup.recurring "digest", ReportJob, cron: "0 8 * * mon-fri", timezone: "Europe/London", args: {name: "digest"}
end
```

[Workers](/guide/workers) · [Queues](/guide/queues) · [Recurring](/guide/recurring) · [Settings](/reference/settings)

## Hooks

```crystal
class AppWorker < Slate::Worker
  def build_job(job : Slate::Job) : Slate::Job
    job                                       # give it what it needs
  end

  def around_perform(job : Slate::Job, & : -> Nil) : Nil
    yield
  end

  def on_failed(job : Slate::Job?, job_name : String, error : Exception) : Nil
  end
end
```

[Dependencies & Hooks](/guide/dependencies)

## Commands

| | |
| --- | --- |
| `bin/worker` | Run jobs |
| `bin/worker status` | Jobs per queue, processes, schedules |
| `bin/worker failed --limit 50` | What failed, and why |
| `bin/worker retry 42 43`, `retry --all` | Run failed jobs again |
| `bin/worker discard 44` | Drop waiting jobs |
| `bin/worker delete 45`, `delete --all` | Delete failed jobs |
| `bin/worker batches` | Batches and their progress |
| `bin/worker prune --older-than 7d` | Delete old ones |

[Command Line](/guide/command-line)

## Tests

```crystal
require "slate/testing"

Slate::Testing.capture do |jobs|
  SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")
  jobs.of(SendReceiptJob).size
end
Slate::Testing.perform_enqueued(db, AppWorker.new)
SendReceiptJob.perform_now(AppWorker.new, order_id: 1, email: "ada@example.com")
```

[Testing](/guide/testing)
