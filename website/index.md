---
layout: home
title: Slate — Background jobs in your own database
titleTemplate: false

hero:
  name: Slate
  text: Background jobs in your own database
  tagline: Send the email after the response. Slate keeps jobs in a table next to your data, on PostgreSQL, MySQL or SQLite, so there's no Redis to run and no job without its data.
  image:
    src: /logo.svg
    alt: Slate
  actions:
    - theme: brand
      text: Get Started
      link: /guide/quick-start
    - theme: alt
      text: Why Slate?
      link: /guide/introduction
    - theme: alt
      text: GitHub
      link: https://github.com/runcobo/slate
---

<div class="home-section home-first">

## Define it, enqueue it, run it

<p class="home-lead">A job is a class with a <code>perform</code> method. The compiler checks its arguments wherever you enqueue it.</p>

::: code-group

```crystal [Define]
class SendReceiptJob < Slate::Job
  queue :mail
  retry 5

  def perform(order_id : Int64, email : String)
    # send the email
  end
end
```

```crystal [Enqueue]
SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")

SendReceiptJob.set(wait: 10.minutes)
  .enqueue(db, order_id: 1, email: "ada@example.com")
```

```crystal [Run]
Slate.run(db, concurrency: 10, queues: [:mail, :*]) do |setup|
  setup.recurring "stats", RefreshStatsJob, every: 10.minutes
end
```

:::

</div>

<div class="home-section">

## Saved together, or not at all

<p class="home-lead">With a queue in another system, a job can start before your data is saved, or go missing after it is. Here both are rows in one transaction.</p>

```crystal
db.transaction do |tx|
  tx.connection.exec "INSERT INTO orders (id, email) VALUES (1, 'ada@example.com')"
  SendReceiptJob.enqueue(tx, order_id: 1, email: "ada@example.com")
end
```

</div>

<div class="home-section">

## See what's going on

<p class="home-lead">The dashboard mounts in any Crystal web server. Search jobs, read their errors, and run them again.</p>

<div class="dashboard-shot">
<img class="for-light" src="/dashboard-light.png" alt="The Slate dashboard: counts of finished, failed and waiting jobs, a live chart, the last seven days, queues and processes" width="1800" height="1125">
<img class="for-dark" src="/dashboard-dark.png" alt="The Slate dashboard in dark colors" width="1800" height="1125">
</div>

</div>

<div class="home-section">

## What's in the box

<div class="card-grid home-features">
<a class="card" href="./guide/retries">
<img src="/icons/route.svg" alt="" width="24" height="24">

**Retries**

With a growing wait, and other rules for the errors you name.

</a>
<a class="card" href="./guide/recurring">
<img src="/icons/server.svg" alt="" width="24" height="24">

**Schedules**

Every ten minutes, or by cron in any time zone. No cron daemon.

</a>
<a class="card" href="./guide/unique">
<img src="/icons/shield.svg" alt="" width="24" height="24">

**Unique jobs**

Ask ten times, run once.

</a>
<a class="card" href="./guide/batches">
<img src="/icons/layers.svg" alt="" width="24" height="24">

**Batches**

Run something when a thousand jobs are done.

</a>
<a class="card" href="./guide/queues">
<img src="/icons/queue.svg" alt="" width="24" height="24">

**Queues**

In strict order or by weight, with limits for the slow ones.

</a>
<a class="card" href="./guide/workers">
<img src="/icons/database.svg" alt="" width="24" height="24">

**Any number of workers**

They share the work without getting in each other's way.

</a>
<a class="card" href="./guide/testing">
<img src="/icons/book.svg" alt="" width="24" height="24">

**Testing**

Check what was enqueued, or run it right there.

</a>
<a class="card" href="./guide/command-line">
<img src="/icons/terminal.svg" alt="" width="24" height="24">

**Command line**

See and fix jobs from a terminal on the server.

</a>
</div>

</div>

<div class="home-section home-start">

## Try it now

On SQLite, there's no server to set up.

[Run your first job →](/guide/quick-start){.home-cta}

</div>
