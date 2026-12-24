---
description: What Slate does, why it keeps jobs in your database, what you give up, and whether it fits your app.
---

# Why Slate?

Some work shouldn't make a visitor wait: sending an email, resizing a photo, calling a slow API. You put it in a **job**, and a separate process, the **worker**, does it.

```crystal
class SendReceiptJob < Slate::Job
  def perform(order_id : Int64, email : String)
    # send the email
  end
end

SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")
```

Slate stores that job as a row in your PostgreSQL, MySQL or SQLite database.

## Why in the database?

**Jobs and data stay together.** With a queue in Redis, you save an order and then enqueue its receipt, in two systems. If the program stops in between, the receipt is lost. If you enqueue first, the worker may look for an order that isn't there yet. In one database, both are part of [one transaction](/guide/enqueueing#in-a-transaction).

**There's less to run.** No second server to install, secure, monitor and back up. Your database backup includes the jobs.

**You can look inside.** It's a table. When you wonder what's going on, ask with SQL, or open the [dashboard](/guide/dashboard).

## How it works

<Flow>
<FlowStep title="Enqueue" note="Your app adds a row" />
<FlowStep title="Claim" note="A worker takes it, and no other can" />
<FlowStep title="Perform" note="Your code runs in a fiber" />
<FlowStep title="Finish" note="Done, or tried again later" />
</Flow>

Workers claim jobs with `FOR UPDATE SKIP LOCKED`, which lets each take the next free row without waiting for the others. On SQLite, where only one connection writes at a time, that isn't needed.

## What you give up

- **Some of your database's capacity.** Each job is a few small writes. For most apps that's nothing. If you need many thousands of jobs a second, a queue built for that will do better.
- **Instant start, outside PostgreSQL.** Workers look for new jobs once a second. On PostgreSQL they can [be told at once](/guide/workers#start-jobs-at-once).
- **Running exactly once.** No queue can promise it. After a crash, [a job may run again](/guide/production#a-job-can-run-twice), so a second run must do no harm.
- **Killing a job that hangs.** Crystal can't stop a fiber from outside. Set [timeouts](/guide/production#long-jobs) on what the job calls.
- **A long history.** Slate is young, and before 1.0 a minor version can change things. Read the [release notes](https://github.com/runcobo/slate/releases) before you update.

It fits any Crystal app that has one of the three databases. It needs no framework.

::: tip Using Runcobo?
`bin/cobo add queue` sets up everything, including the dashboard. Start with Runcobo's [guide to jobs](https://runcobo.github.io/runcobo/guide/jobs), and come back here for the details.
:::

## Start here

<div class="card-grid">
<a class="card link" href="./quick-start">

**Quick Start** →

From an empty folder to a running worker.

</a>
<a class="card link" href="./installation">

**Installation** →

Add Slate to the app you have.

</a>
<a class="card link" href="./cheatsheet">

**Cheat Sheet** →

Everything on one page.

</a>
</div>
