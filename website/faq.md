---
description: Short answers about Slate — Redis, frameworks, speed, exactly once, and moving from Sidekiq or Solid Queue.
---

# FAQ

### Do I need Runcobo?

No. Slate works in any Crystal program with one of the three databases. [Runcobo](https://runcobo.github.io/runcobo/) apps can set it up with one command, `bin/cobo add queue`.

### Why not Redis?

You can't save an order in your database and a job in Redis at the same moment. In one database you can. [More about this](/guide/introduction#why-in-the-database).

### How fast is it?

Fast enough that the work in your jobs matters more. It depends on your database, so measure with your own jobs. If you need many thousands a second, look for something else.

### Does it hurt my database?

Each job is a few small writes, and each worker asks for new jobs once a second. Finished jobs are deleted, so the table stays small. If you'd like to keep them apart anyway, give Slate a database of its own. You then lose [transactions that cover both](/guide/enqueueing#in-a-transaction).

### Can a job run exactly once?

No queue can promise that. [Write jobs](/guide/production#a-job-can-run-twice) that can run again.

### Can I cancel a running job?

No. You can discard one that's waiting. For a long job, let it check now and then whether it should go on.

### Do jobs run in parallel?

They run at the same time, in fibers, and take turns while they wait. To use several processor cores, run several workers.

### Can I use it with several apps?

Each app needs its own tables, since a worker can only run the job classes that were compiled into it.

### Is SQLite good enough?

For one server, yes. One process writes at a time, so it isn't meant for hundreds of jobs a second.

### I know Sidekiq or Solid Queue

Much will be familiar:

| | Slate |
| --- | --- |
| `perform_later`, `perform_async` | `SendReceiptJob.enqueue(db, ...)` |
| `set(wait: 5.minutes)`, `perform_in` | `SendReceiptJob.set(wait: 5.minutes)` |
| `retry_on`, `discard_on` | The same |
| `sidekiq_options queue:` | `queue :mail` |
| The dead set | Jobs with the status `failed` |
| Batches with callbacks | `Slate::Batch` |
| `sidekiq-cron`, `recurring.yml` | `setup.recurring` |
| `Sidekiq::Web`, Mission Control | `Slate::Web` |

What's different: the arguments have types, and you say which database or transaction to enqueue in.
