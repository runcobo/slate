---
description: Give jobs a database, a mailer or a client, and run code around every job and after every failure.
---

# Dependencies & Hooks

A job usually needs something: your queries, a mailer, an API client. A `Slate::Worker` hands it over before each run.

```crystal [src/jobs/app_job.cr]
abstract class AppJob < Slate::Job
  getter! db : DB::Database
  getter! mailer : Mailer

  def inject(@db : DB::Database, @mailer : Mailer) : self
    self
  end
end

class AppWorker < Slate::Worker
  def initialize(@db : DB::Database, @mailer : Mailer)
  end

  def build_job(job : Slate::Job) : Slate::Job
    job.as(AppJob).inject(@db, @mailer)
  end
end
```

```crystal [src/jobs/send_receipt_job.cr]
class SendReceiptJob < AppJob
  def perform(order_id : Int64, email : String)
    mailer.deliver(email, "Your receipt")
  end
end
```

```crystal [src/worker.cr]
Slate.run(db, worker: AppWorker.new(db, Mailer.new))
```

Every run gets a new job object, so what you store in it stays there. What you inject is shared by all running jobs, so it must cope with several fibers. A `DB::Database` does.

## Hooks {#hooks}

```crystal
class HookedWorker < Slate::Worker
  def around_perform(job : Slate::Job, & : -> Nil) : Nil
    started = Time.instant
    yield
    Log.info { "#{job.class.job_name} took #{(Time.instant - started).total_seconds}s" }
  end

  def on_failed(job : Slate::Job?, job_name : String, error : Exception) : Nil
    Log.error(exception: error) { "#{job_name} failed for good" }
  end
end
```

| | |
| --- | --- |
| `build_job(job)` | Before each run. Returns the job |
| `around_perform(job) { }` | Around each run. An error raised here counts as the job's |
| `on_failed(job, job_name, error)` | When a job [fails for good or is discarded](/guide/retries#how-a-job-ends), not on each retry. `job` is `nil` if its class no longer exists |
| `on_shutdown` | When the worker stops, after waiting for running jobs |

`on_failed` is the place to tell an error tracker. An error raised in it is logged and does no harm.

### One rule for every job

`around_perform` can turn an error into another run, for all jobs together:

```crystal
class RateLimited < Exception; end

class PatientWorker < Slate::Worker
  def around_perform(job : Slate::Job, & : -> Nil) : Nil
    yield
  rescue error : RateLimited
    job.retry_job(1.minute, "rate limited") if job.attempt < 10
    raise error
  end
end
```
