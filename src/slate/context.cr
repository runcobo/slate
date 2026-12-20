require "json"
require "log"

module Slate
  # Values carried from where a job is enqueued to where it runs, such as the
  # request's ID and locale. Read them in a job, or in `Worker#around_perform`,
  # with `job.context`.
  alias Context = Hash(String, String)

  @@context_capturers = [] of Context -> Nil

  # Adds values to the context of every job enqueued from now on. The block
  # runs at enqueue, where the values are current:
  #
  # ```
  # Slate.capture_context { |context| context["locale"] = I18n.locale }
  # ```
  #
  # The `request_id` in `Log.context` is captured without a block, and set in
  # `Log.context` again while the job runs.
  def self.capture_context(&block : Context -> Nil) : Nil
    @@context_capturers << block
  end

  # :nodoc:
  def self.current_context : String?
    context = Context.new
    if request_id = ::Log.context.metadata[:request_id]?.try(&.as_s?)
      context["request_id"] = request_id
    end
    @@context_capturers.each &.call(context)
    context.empty? ? nil : context.to_json
  end

  # :nodoc:
  def self.parse_context(json : String?) : Context
    return Context.new unless json
    Context.from_json(json)
  rescue JSON::ParseException | TypeCastError
    Context.new
  end
end
