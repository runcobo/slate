require "../slate"

module Slate
  # Helpers for specs: `require "slate/testing"`.
  module Testing
    # Jobs enqueued inside a `capture` block, in order.
    class Captured
      include Enumerable(Recorded)

      def initialize(@jobs : Array(Recorded))
      end

      def each(& : Recorded ->)
        @jobs.each { |job| yield job }
      end

      def size : Int32
        @jobs.size
      end

      # The arguments of each captured job of this class, typed.
      def of(job_class : T.class) : Array(T::Arguments) forall T
        @jobs.select { |job| job.job_name == job_class.job_name }.map { |job| T::Arguments.from_json(job.arguments) }
      end

      # Whether a job was enqueued with these arguments, built with the job class's
      # `arguments` (same parameters as `perform`, checked at compile time):
      # `jobs.enqueued?(Notes::NotifyLikeJob.arguments(note_id: 1, actor_id: 2))`.
      def enqueued?(expected : T) : Bool forall T
        @jobs.any? { |job| job.job_name == T.job_name && T.from_json(job.arguments) == expected }
      end
    end

    # Records the jobs enqueued in the block. The jobs are still stored as usual.
    def self.capture(& : Captured ->)
      previous = Slate.recorder
      jobs = [] of Recorded
      Slate.recorder = jobs
      begin
        yield Captured.new(jobs)
      ensure
        Slate.recorder = previous
      end
    end

    # Runs every ready job, and the jobs they enqueue, in this fiber through `worker`.
    # With `include_scheduled`, also runs jobs scheduled for later (and retries). `only`
    # runs just these job classes, leaving the rest queued; `limit` stops after that many
    # runs. Returns how many jobs ran.
    def self.perform_enqueued(db, worker : Worker = Worker.new, *, include_scheduled : Bool = false,
                              only = nil, limit : Int32? = nil) : Int32
      names = only.try(&.map(&.job_name).to_a)
      Slate.runner(db, worker: worker, trap_signals: false, env: {} of String => String)
        .drain(include_scheduled, names, limit)
    end
  end
end
