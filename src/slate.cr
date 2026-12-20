# Background jobs stored in the application's database. Require it after the database
# driver (`require "pg"`, `require "mysql"` or `require "sqlite3"`), then add the tables
# with `Slate::Migrations.install` (see the README).
require "db"
require "json"
require "log"
require "digest/sha256"
require "./slate/context"
require "./slate/store"
require "./slate/enqueue"
require "./slate/job"
require "./slate/worker"
require "./slate/config"
require "./slate/schedule"
require "./slate/batch"
require "./slate/runner"
require "./slate/migrations"
require "./slate/admin"

module Slate
  # The version in shard.yml.
  VERSION = {{ `shards version "#{__DIR__}/.."`.chomp.stringify }}
end
