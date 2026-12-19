require "spec"
require "pg"
require "mysql"
require "sqlite3"
require "../src/slate"
require "../src/slate/testing"

# DATABASE_URL picks the engine; SQLite in tmp/ by default. The tables are dropped and
# created again before the run.
DATABASE_URL = ENV["DATABASE_URL"]? || "sqlite3:./tmp/test.sqlite3?busy_timeout=5000&journal_mode=wal"

Dir.mkdir_p("tmp")
TEST_DB = DB.open(DATABASE_URL)
%w(slate_jobs slate_processes slate_recurring_tasks slate_batches).each do |table|
  TEST_DB.exec "DROP TABLE IF EXISTS #{table}"
end
Slate::Migrations.load(TEST_DB)
TEST_ENGINE = Slate::Store.for(TEST_DB).engine
