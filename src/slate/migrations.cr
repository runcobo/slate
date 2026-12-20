module Slate
  # The queue's tables as dbmate-style migrations (`-- migrate:up` / `-- migrate:down`),
  # one set per engine. A released step never changes; later versions add steps.
  module Migrations
    # File name suffixes, in order; projects are matched on them.
    SUFFIXES = %w(
      _create_slate.sql
      _add_slate_unique_and_recurring.sql
      _add_slate_batches.sql
      _add_slate_context.sql
    )

    SQL = {
      Engine::Postgresql => [
        {{ read_file("#{__DIR__}/sql/postgresql/1_create_slate.sql") }},
        {{ read_file("#{__DIR__}/sql/postgresql/2_add_slate_unique_and_recurring.sql") }},
        {{ read_file("#{__DIR__}/sql/postgresql/3_add_slate_batches.sql") }},
        {{ read_file("#{__DIR__}/sql/postgresql/4_add_slate_context.sql") }},
      ],
      Engine::Mysql => [
        {{ read_file("#{__DIR__}/sql/mysql/1_create_slate.sql") }},
        {{ read_file("#{__DIR__}/sql/mysql/2_add_slate_unique_and_recurring.sql") }},
        {{ read_file("#{__DIR__}/sql/mysql/3_add_slate_batches.sql") }},
        {{ read_file("#{__DIR__}/sql/mysql/4_add_slate_context.sql") }},
      ],
      Engine::Sqlite => [
        {{ read_file("#{__DIR__}/sql/sqlite/1_create_slate.sql") }},
        {{ read_file("#{__DIR__}/sql/sqlite/2_add_slate_unique_and_recurring.sql") }},
        {{ read_file("#{__DIR__}/sql/sqlite/3_add_slate_batches.sql") }},
        {{ read_file("#{__DIR__}/sql/sqlite/4_add_slate_context.sql") }},
      ],
    }

    # Writes the steps `directory` lacks as `<timestamp><suffix>`, one second apart,
    # and returns their paths. Existing steps are left alone.
    def self.install(directory : String | Path, engine : Engine, now : Time = Time.local) : Array(Path)
      directory = Path[directory]
      Dir.mkdir_p(directory)
      existing = Dir.children(directory)
      written = [] of Path
      SUFFIXES.each_with_index do |suffix, index|
        next if existing.any?(&.ends_with?(suffix))
        path = directory / "#{(now + written.size.seconds).to_s("%Y%m%d%H%M%S")}#{suffix}"
        File.write(path, SQL[engine][index])
        written << path
      end
      written
    end

    # The statements of every step's up part, in order.
    def self.up(engine : Engine) : Array(String)
      SQL[engine].flat_map do |sql|
        sql.split("-- migrate:down").first.sub("-- migrate:up", "").split(/;\s*\n/).map(&.strip).reject(&.empty?)
      end
    end

    # Creates the tables on `db` without a migration tool, for example in a test
    # database. Projects with migrations use `install` instead.
    def self.load(db : DB::Database) : Nil
      engine = Store.for(db).engine
      up(engine).each { |statement| db.exec(statement) }
    end
  end
end
