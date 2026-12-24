---
description: Check which jobs your code enqueues, run them in a spec, and test one job on its own.
---

# Testing

```crystal [spec/spec_helper.cr]
require "spec"
require "../src/app"
require "slate/testing"
```

Create the tables in the test database once, with your migrations or with `Slate::Migrations.load(db)`.

## Was it enqueued?

```crystal
it "sends a receipt" do
  Slate::Testing.capture do |jobs|
    place_order(db, email: "ada@example.com")

    jobs.enqueued?(SendReceiptJob.arguments(order_id: 1, email: "ada@example.com")).should be_true
    jobs.of(SendReceiptJob).map(&.email).should eq(["ada@example.com"])
  end
end
```

`jobs.of` gives you the arguments, with their types. The jobs are stored as usual.

## Run them

```crystal
it "marks the order as confirmed" do
  place_order(db, email: "ada@example.com")
  Slate::Testing.perform_enqueued(db).should eq(1)
end
```

It runs all ready jobs, one after another, and those they enqueue, and returns how many ran. If your jobs need [dependencies](/guide/dependencies), pass your worker as the second argument.

| | |
| --- | --- |
| `include_scheduled: true` | Also jobs that are due later, and retries |
| `only: [SendReceiptJob]` | Just these classes |
| `limit: 1` | Stop after so many |

A job that raises doesn't fail your spec, because a worker would carry on too. Check what it did, or look at its status in the table.

## One job by itself

```crystal
it "raises for an unknown order" do
  expect_raises(Exception) do
    SendReceiptJob.perform_now(Slate::Worker.new, order_id: 0, email: "ada@example.com")
  end
end
```

`perform_now` stores nothing, and errors come straight to you.

## Start clean

If your specs run in transactions that you roll back, pass the transaction when you enqueue, and the jobs go with it. Otherwise, delete them before each one:

```crystal
Spec.before_each { db.exec "DELETE FROM slate_jobs" }
```
