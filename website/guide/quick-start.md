---
description: From an empty folder to a worker that runs, retries and reports jobs, on SQLite.
---

# Quick Start

You'll write a job that sends a receipt, enqueue it, and run it in a worker. Then you'll make it fail, and watch Slate try again. It uses SQLite, so there's nothing to set up.

## 1. Create a project

```sh
crystal init app shop
cd shop
```

Add this to the end of `shard.yml`:

```yaml [shard.yml]
dependencies:
  slate:
    github: runcobo/slate
    version: ~> 0.4.0
  sqlite3:
    github: crystal-lang/crystal-sqlite3
    version: ~> 0.24.0
```

```sh
shards install
mkdir -p src/jobs bin
```

## 2. Write a job

```crystal [src/jobs/send_receipt_job.cr]
class SendReceiptJob < Slate::Job
  def perform(order_id : Int64, email : String)
    puts "Receipt for order #{order_id} sent to #{email}"
  end
end
```

And a file that loads everything:

```crystal [src/app.cr]
require "sqlite3"
require "slate"
require "./jobs/*"

DATABASE_URL = "sqlite3:./shop.db?journal_mode=wal&busy_timeout=5000"
```

## 3. Create the tables

```crystal [src/setup.cr]
require "./app"

DB.open(DATABASE_URL) { |db| Slate::Migrations.load(db) }
```

```sh
crystal run src/setup.cr
```

A real app would use [migrations](/guide/installation#create-the-tables).

## 4. Enqueue it

```crystal [src/order.cr]
require "./app"

DB.open(DATABASE_URL) do |db|
  SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")
end
```

```sh
crystal run src/order.cr
```

Nothing is printed. The job is a row in `shop.db`, waiting.

`enqueue` takes the arguments of `perform`. Leave out `email`, and the program won't compile:

```text
Error: missing argument: email

Overloads are:
 - SendReceiptJob.enqueue(__db, *, order_id : Int64, email : String)
```

## 5. Run a worker

```crystal [src/worker.cr]
require "./app"

Log.setup(:info)

DB.open(DATABASE_URL) do |db|
  next Slate::Admin.new(db).run(ARGV) unless ARGV.empty?

  Slate.run(db)
end
```

```sh
crystal build src/worker.cr -o bin/worker
bin/worker
```

```text
INFO - slate: queue_started -- process_id: 1, ...
Receipt for order 1 sent to ada@example.com
INFO - slate: queue_job_finished -- duration_ms: 0.4 -- job_id: 1, job_name: "SendReceiptJob", attempt: 1
```

Leave it running. In another terminal, run `crystal run src/order.cr` again: the worker prints the receipt within a second. Stop it with <kbd>Ctrl</kbd>+<kbd>C</kbd>, and it finishes what it's doing first.

## 6. Make it fail

Mail servers have bad days. Add a line to `perform`:

```crystal [src/jobs/send_receipt_job.cr]
class SendReceiptJob < Slate::Job
  def perform(order_id : Int64, email : String)
    raise "Mail server is down" if attempt == 1
    puts "Receipt for order #{order_id} sent to #{email}"
  end
end
```

`attempt` is 1 on the first run. Build the worker, enqueue a job and start it:

```sh
crystal build src/worker.cr -o bin/worker
crystal run src/order.cr
bin/worker
```

The log shows the error and when the job runs again, which is after 15 seconds or a little more:

```text
WARN - slate: Job failed, retrying at 2026-12-24 06:27:40 UTC
```

The second run succeeds. You wrote no code for that: by default, a job is retried three times.

## 7. Take a look

With an argument, your worker is a command-line tool:

```sh
bin/worker status
```

```text
QUEUE    SCHEDULED  READY  RUNNING  FAILED  DISCARDED  FINISHED
default  0          0      0        0       0          2
```

## Where to go next

- **Use it for real.** Enqueue in [the same transaction](/guide/enqueueing#in-a-transaction) as your data.
- **Decide what happens on errors.** [Retries & Failures](/guide/retries).
- **Get a web page for this.** The [Dashboard](/guide/dashboard).
- **Look something up.** The [Cheat Sheet](/guide/cheatsheet) has it all on one page.
