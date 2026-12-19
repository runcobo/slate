module Slate
  # Hooks a worker process calls around each job. Subclass it to give jobs their
  # dependencies, as `RouteHandler#build_action` does for actions.
  class Worker
    # Called before each job runs. Return the job, with its dependencies set.
    def build_job(job : Job) : Job
      job
    end

    # Wraps each run of `perform`; yield to run it. Errors raised here count as the
    # job's errors, so this is where to turn an error into `job.retry_job(...)` or to
    # add logging context.
    def around_perform(job : Job, & : -> Nil) : Nil
      yield
    end

    # Called when a job fails for the last time or is discarded, for example to send an
    # alert. `job` is nil when no class answers to the stored `job_name`. Errors raised
    # here are logged and ignored.
    def on_failed(job : Job?, job_name : String, error : Exception) : Nil
    end

    # Called at shutdown after waiting for running jobs, before the ones still running
    # are put back for another process, for example to release what they hold.
    def on_shutdown : Nil
    end
  end
end
