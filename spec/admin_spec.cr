require "./spec_helper"

module AdminSpec
  class NoteJob < Slate::Job
    queue :mail

    def perform(id : Int64)
    end
  end
end

private def admin(*args : String) : String
  output = IO::Memory.new
  Slate::Admin.new(TEST_DB, output).run(args.to_a)
  output.to_s
end

describe Slate::Admin do
  before_each do
    %w(slate_jobs slate_processes slate_recurring_tasks slate_batches).each { |table| TEST_DB.exec "DELETE FROM #{table}" }
  end

  it "shows, retries, discards and prunes jobs" do
    ids = (1..3).map { |id| AdminSpec::NoteJob.enqueue(TEST_DB, id: id.to_i64).id }
    old = Time.utc - 3.days
    ph = TEST_ENGINE.postgresql? ? {"$1", "$2", "$3"} : {"?", "?", "?"}
    TEST_DB.exec "UPDATE slate_jobs SET status = 'failed', error_class = 'Boom', error_message = #{ph[0]}, finished_at = #{ph[1]} WHERE id = #{ph[2]}",
      "line one\nline two", old, ids[0]
    Slate::Batch.create(TEST_DB, description: "import") { }

    status = admin("status")
    status.should contain("mail   0          2      0        1       0          0")
    status.should contain("Unfinished batches: 1")
    admin("failed").should contain("Boom   line one line two")
    admin("batches").should contain("import")

    admin("discard", ids[1].to_s).should eq("Discarded 1 job\n")
    admin("retry", "--all").should eq("Retrying 2 jobs\n")
    admin("discard", ids[1].to_s).should eq("Discarded 1 job\n")
    TEST_DB.exec "UPDATE slate_jobs SET finished_at = #{ph[0]} WHERE status = 'discarded'", old
    admin("prune", "--older-than", "1d").should eq("Deleted 1 jobs and 0 batches\n")
    admin("discard", ids[2].to_s).should eq("Discarded 1 job\n")
    admin("delete", ids[2].to_s).should eq("Deleted 1 job\n")
    admin("delete", "--all").should eq("Deleted 0 jobs\n")

    expect_raises(ArgumentError, "Job ids are numbers") { admin("retry", "x") }
    expect_raises(ArgumentError, "Usage") { admin("unknown") }
  end
end
