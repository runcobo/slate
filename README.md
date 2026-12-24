# Slate

[![CI](https://github.com/runcobo/slate/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/runcobo/slate/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/runcobo/slate)](https://github.com/runcobo/slate/releases)
[![Docs](https://img.shields.io/badge/docs-online-blue)](https://runcobo.github.io/slate/)
[![Crystal](https://img.shields.io/badge/crystal-%3E%3D%201.22-black?logo=crystal)](https://crystal-lang.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Background jobs for Crystal, in your own database. Slate keeps jobs in a table next to your data, on PostgreSQL, MySQL or SQLite, so there's no Redis to run, and a job is saved in the same transaction as the data it's about.

**[Quick Start](https://runcobo.github.io/slate/guide/quick-start)** · [Why Slate?](https://runcobo.github.io/slate/guide/introduction) · [Cheat Sheet](https://runcobo.github.io/slate/guide/cheatsheet) · [Documentation](https://runcobo.github.io/slate/)

## Define it, enqueue it, run it

```crystal
class SendReceiptJob < Slate::Job
  queue :mail
  retry 5

  def perform(order_id : Int64, email : String)
    # send the email
  end
end

# Saved with the order, or not at all
db.transaction do |tx|
  tx.connection.exec "INSERT INTO orders (id, email) VALUES (1, 'ada@example.com')"
  SendReceiptJob.enqueue(tx, order_id: 1, email: "ada@example.com")
end

# In the worker
Slate.run(db, concurrency: 10)
```

The compiler checks the arguments wherever you enqueue. A missing or mistyped one doesn't compile.

![The Slate dashboard](website/public/dashboard-light.png)

## Features

- [Retries](https://runcobo.github.io/slate/guide/retries) with a growing wait, and other rules for the errors you name
- [Recurring jobs](https://runcobo.github.io/slate/guide/recurring), at intervals or by cron in any time zone
- [Unique jobs](https://runcobo.github.io/slate/guide/unique) and [batches](https://runcobo.github.io/slate/guide/batches) with callbacks
- [Queues](https://runcobo.github.io/slate/guide/queues) in strict order or by weight, with limits of their own
- A [dashboard](https://runcobo.github.io/slate/guide/dashboard) for any Crystal web server, and [commands](https://runcobo.github.io/slate/guide/command-line) for the terminal
- [Helpers for specs](https://runcobo.github.io/slate/guide/testing)

## Install

Add Slate next to your database driver, and run `shards install`:

```yaml
dependencies:
  slate:
    github: runcobo/slate
    version: ~> 0.4.0
```

Then [create the tables and write a worker](https://runcobo.github.io/slate/guide/installation). In a [Runcobo](https://github.com/runcobo/runcobo) app, `bin/cobo add queue` does it all.

## Contributing

[Contributing](https://runcobo.github.io/slate/contributing) explains how to run the tests on each database.

## License

[MIT](LICENSE)
