---
description: Put jobs in separate queues, decide which go first, and keep slow work from blocking the rest.
---

# Queues & Priorities

A queue is only a name. Use one as soon as you mention it:

```crystal
class SendMailJob < Slate::Job
  queue :mail

  def perform(to : String)
  end
end
```

Jobs without one go to `default`. The worker decides which queues it reads, and in what order.

## In strict order

```crystal
Slate.run(db, queues: [:urgent, :mail, :*])
```

`mail` is read only when `urgent` is empty. `:*`, always last, is every queue you didn't name. Leave out `:*`, and other queues aren't read at all, which is easy to forget when you add one.

The default is `[:*]`.

## By weight

With a strict order, a queue that's never empty starves the ones after it. Weights share instead:

```crystal
Slate.run(db, queues: {urgent: 6, default: 3, low: 1})
```

Each time, one queue is picked to be first: `urgent` six times out of ten, `low` once. If it's empty, the others get their turn. Weights can't be combined with `:*`, so name every queue.

## With a limit of its own {#groups}

Reports take minutes and a lot of memory. Allow one at a time, and let everything else go on:

```crystal
Slate.run(db, concurrency: 10, queues: [:default, :*]) do |setup|
  setup.group "reports", concurrency: 1, queues: [:reports]
end
```

A group has its own `concurrency`, on top of the main one. A queue can be in one place only, and `:*` doesn't include queues that belong to a group.

The limit is per process. With three workers, three reports can run. For one in total, run that group in a single worker.

## Priorities

Within a queue, jobs with a lower number go first, and older ones before newer:

```crystal
class ExportJob < Slate::Job
  priority 10

  def perform
  end
end

ExportJob.set(priority: -1).enqueue(db)   # this one in a hurry
```

Priorities don't matter between queues.

## How many queues?

Few. Name them by how long a job may wait, such as `urgent`, `default` and `low`, or give one to work that needs its own limit. A queue for each job class only makes the list longer.

Without a new build, `SLATE_QUEUES` changes them: `urgent,default,*` or `urgent:6,default:3`.
