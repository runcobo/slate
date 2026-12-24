---
description: Enqueue jobs now, later or in bulk, and in the same transaction as your data.
---

# Enqueueing

The examples use this job:

```crystal
class SendReceiptJob < Slate::Job
  def perform(order_id : Int64, email : String)
  end
end
```

```crystal
SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")
```

First comes the database, then the arguments of `perform`, by name.

## In a transaction {#in-a-transaction}

This is what a queue in your database is for. Pass the transaction, and the job is saved with your data or not at all:

```crystal
db.transaction do |tx|
  order_id = tx.connection.scalar("INSERT INTO orders (email) VALUES ('ada@example.com') RETURNING id").as(Int64)
  SendReceiptJob.enqueue(tx, order_id: order_id, email: "ada@example.com")
end
```

If anything raises, there's no order and no job. And no worker sees the job before the order is there.

::: warning Pass `tx`, not `db`
`enqueue(db, ...)` inside the block uses another connection. The job is saved even if the transaction isn't.
:::

You can pass a `DB::Database`, a `DB::Connection`, a `DB::Transaction` or the queries that [crsql](https://shootingfly.github.io/sqlc-gen-crystal/) generates:

```crystal
store.transaction do |tx|
  order = tx.create_order(email: "ada@example.com")
  SendReceiptJob.enqueue(tx, order_id: order.id, email: order.email)
end
```

## Later

```crystal
SendReceiptJob.set(wait: 10.minutes).enqueue(db, order_id: 1, email: "ada@example.com")
SendReceiptJob.set(at: Time.utc(2027, 1, 1, 8)).enqueue(db, order_id: 1, email: "ada@example.com")
```

It becomes ready at that time, and runs when a worker is free. For something that repeats, use a [recurring job](/guide/recurring).

## With other settings

`set` changes a job's settings for one enqueue:

| | |
| --- | --- |
| `wait: 10.minutes` | Not before then |
| `at: time` | Not before that moment. Use this or `wait` |
| `queue: :urgent` | Another queue |
| `priority: -1` | Before others in its queue |
| `unique: false` | Even if [the same one is waiting](/guide/unique) |
| `batch: batch` | As part of a [batch](/guide/batches) |

You can keep the result and use it many times:

```crystal
bulk_mail = SendReceiptJob.set(queue: :bulk, priority: 10)
bulk_mail.enqueue(db, order_id: 1, email: "ada@example.com")
bulk_mail.enqueue(db, order_id: 2, email: "grace@example.com")
```

## Many at once

```crystal
SendReceiptJob.enqueue_all(db) do |bulk|
  bulk.add(order_id: 1, email: "ada@example.com")
  bulk.add(order_id: 2, email: "grace@example.com")
end
```

Each job is an insert of its own. For hundreds of them, pass a transaction, which is much faster and saves all or none.

## What you get back

```crystal
enqueued = SendReceiptJob.enqueue(db, order_id: 1, email: "ada@example.com")
enqueued.id           # Int64
enqueued.job_name     # "SendReceiptJob"
enqueued.queue        # "default"
enqueued.run_at       # Time
enqueued.duplicate?   # true if a unique job was there already
```
