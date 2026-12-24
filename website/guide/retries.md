---
description: What happens when a job raises — retries, waits, errors to give up on, and what to do after the last run.
---

# Retries & Failures

When `perform` raises, the job runs again later. By default that happens up to three times, after about 15, 30 and 60 seconds.

```crystal
class ChargeCardJob < Slate::Job
  retry 5

  def perform(payment_id : Int64)
  end
end
```

`retry 5` means up to six runs: the first and five more. `retry 0` means one.

## The wait

It starts at 15 seconds and doubles, up to an hour, plus up to 25% at random. That way a thousand jobs that failed together don't all come back together. Choose your own with `backoff`, which gets 1 for the first retry:

```crystal
class SyncJob < Slate::Job
  retry 10, backoff: ->(attempt : Int32) { (attempt * 5).minutes }

  def perform
  end
end
```

## Rules for certain errors {#rules-for-certain-errors}

```crystal
class RateLimited < Exception; end
class CardDeclined < Exception; end

class CollectPaymentJob < Slate::Job
  discard_on CardDeclined
  retry_on RateLimited, attempts: 20, wait: 1.minute

  def perform(payment_id : Int64)
  end
end
```

**`discard_on`** gives up at once. Use it when trying again can't help.

**`retry_on`** replaces `retry` for these errors. Note that `attempts` counts all runs, the first one included. `wait` can be a span, or depend on the run: `wait: ->(attempt : Int32) { (attempt ** 2).seconds }`.

Both also match subclasses, and take several errors.

## After the last run

A block on `retry_on` runs when the last attempt fails. It gets the error and the job's arguments:

```crystal
class UpstreamError < Exception; end

class TranscribeJob < Slate::Job
  retry_on UpstreamError, attempts: 3, wait: 30.seconds do |error, arguments|
    mark_failed(arguments.recording_id, error.message)
  end

  def perform(recording_id : Int64)
  end

  private def mark_failed(id, reason)
  end
end
```

You've dealt with the failure, so the job ends as `finished`. If the block itself raises, it's `failed` after all.

For every job at once, for example to alert someone, use the worker's [`on_failed`](/guide/dependencies#hooks).

## Ask for another run

Sometimes nothing is wrong, but it's too early. `retry_job` ends the run and starts another after the wait:

```crystal
class CheckPaymentJob < Slate::Job
  def perform(order_id : Int64)
    status = "pending" # ask the payment provider
    retry_job(30.seconds, "still pending") if status == "pending" && attempt < 20
  end
end
```

It ignores the job's retry settings, so check `attempt` yourself, or it goes on forever.

## How a job ends {#how-a-job-ends}

| | Status | Then |
| --- | --- | --- |
| `perform` returns | `finished` | Deleted after an hour |
| It raises, with retries left | `scheduled` | Runs again after the wait |
| It raises on the last run | `failed` | `on_failed` is called |
| It raises a `discard_on` error | `discarded` | `on_failed` is called |
| Its class or arguments no longer fit | `failed`, without a retry | `on_failed` is called |

Failed and discarded jobs are kept for a week, so you can look at them and [run them again](/guide/command-line). Both times are [settings](/reference/settings).
