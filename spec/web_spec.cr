require "./spec_helper"
require "../src/slate/web"

module WebSpec
  class MailJob < Slate::Job
    queue :mail

    def perform(id : Int64)
    end
  end
end

private def web_request(web : Slate::Web, method : String, path : String, body : String? = nil,
                        headers : HTTP::Headers = HTTP::Headers.new) : HTTP::Client::Response
  headers["Host"] ||= "example.test"
  request = HTTP::Request.new(method, path, headers, body)
  io = IO::Memory.new
  response = HTTP::Server::Response.new(io)
  context = HTTP::Server::Context.new(request, response)
  web.next = ->(ctx : HTTP::Server::Context) { ctx.response.print "next" }
  web.call(context)
  response.close
  HTTP::Client::Response.from_io(io.rewind)
end

private def signed_in : HTTP::Headers
  HTTP::Headers{"Authorization" => "Basic #{Base64.strict_encode("admin:secret")}"}
end

private def web : Slate::Web
  Slate::Web.new(TEST_DB, path: "/jobs", username: "admin", password: "secret", location: Time::Location::UTC)
end

private def placeholders(count : Int32) : Array(String)
  TEST_ENGINE.postgresql? ? (1..count).map { |index| "$#{index}" } : Array.new(count, "?")
end

describe Slate::Web do
  before_each do
    %w(slate_jobs slate_processes slate_recurring_tasks slate_batches).each { |table| TEST_DB.exec "DELETE FROM #{table}" }
  end

  it "leaves other paths to the next handler" do
    web_request(web, "GET", "/other").body.should eq("next")
    web_request(web, "GET", "/jobsx").body.should eq("next")
  end

  it "is closed until it has credentials or an authorize block" do
    closed = Slate::Web.new(TEST_DB, path: "/jobs")
    web_request(closed, "GET", "/jobs").status_code.should eq(403)

    response = web_request(web, "GET", "/jobs")
    response.status_code.should eq(401)
    response.headers["WWW-Authenticate"].should contain("Basic")
    wrong = HTTP::Headers{"Authorization" => "Basic #{Base64.strict_encode("admin:nope")}"}
    web_request(web, "GET", "/jobs", headers: wrong).status_code.should eq(401)
    web_request(web, "GET", "/jobs", headers: signed_in).status_code.should eq(200)

    gated = Slate::Web.new(TEST_DB, path: "/jobs") { |context| context.request.headers["X-Admin"]? == "yes" }
    web_request(gated, "GET", "/jobs").status_code.should eq(403)
    web_request(gated, "GET", "/jobs", headers: HTTP::Headers{"X-Admin" => "yes"}).status_code.should eq(200)
  end

  it "needs both a username and a password" do
    expect_raises(ArgumentError) { Slate::Web.new(TEST_DB, username: "admin") }
  end

  it "shows the dashboard, lists and a job, escaping what jobs hold" do
    ids = (1..3).map { |id| WebSpec::MailJob.enqueue(TEST_DB, id: id.to_i64).id }
    ph = placeholders(3)
    TEST_DB.exec "UPDATE slate_jobs SET status = 'failed', error_class = 'Boom', error_message = #{ph[0]}, finished_at = #{ph[1]} WHERE id = #{ph[2]}",
      "<script>alert(1)</script>", Time.utc, ids[0]

    dashboard = web_request(web, "GET", "/jobs", headers: signed_in)
    dashboard.headers["Content-Type"].should contain("text/html")
    dashboard.body.should contain("Dashboard")
    dashboard.body.should contain(%(href="https://github.com/runcobo/slate"))
    dashboard.body.should contain("Slate #{Slate::VERSION}")
    Slate::VERSION.should match(/\A\d+\.\d+\.\d+/)
    dashboard.body.should contain(%(href="/jobs/queues/mail"))
    dashboard.body.should_not contain("<script>alert(1)</script>")
    dashboard.body.should contain("&lt;script&gt;alert(1)&lt;/script&gt;")

    web_request(web, "GET", "/jobs/dead", headers: signed_in).body.should contain("Boom")
    web_request(web, "GET", "/jobs/queues/mail", headers: signed_in).body.should contain("#" + ids[1].to_s)
    job = web_request(web, "GET", "/jobs/jobs/#{ids[0]}", headers: signed_in)
    job.status_code.should eq(200)
    job.body.should contain("&quot;id&quot;: 1")
    web_request(web, "GET", "/jobs/jobs/999999", headers: signed_in).status_code.should eq(404)
    %w(busy queues retries scheduled recurring batches).each do |page|
      web_request(web, "GET", "/jobs/#{page}", headers: signed_in).status_code.should eq(200)
    end

    stats = JSON.parse(web_request(web, "GET", "/jobs/stats.json?since=0", headers: signed_in).body)
    stats["failed"].as_i.should eq(1)
    stats["totals"]["ready"].as_i.should eq(2)
    stats["totals"]["dead"].as_i.should eq(1)
  end

  it "retries, discards and runs jobs from a same-origin POST only" do
    ids = (1..3).map { |id| WebSpec::MailJob.enqueue(TEST_DB, id: id.to_i64).id }
    ph = placeholders(2)
    TEST_DB.exec "UPDATE slate_jobs SET status = 'failed', finished_at = #{ph[0]} WHERE id = #{ph[1]}", Time.utc, ids[0]
    TEST_DB.exec "UPDATE slate_jobs SET status = 'scheduled', run_at = #{ph[0]} WHERE id = #{ph[1]}", Time.utc + 1.hour, ids[1]
    status = ->(id : Int64) { TEST_DB.query_one("SELECT status FROM slate_jobs WHERE id = #{placeholders(1)[0]}", id, as: String) }

    form = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded"}.merge!(signed_in)
    web_request(web, "POST", "/jobs/jobs/retry", "id=#{ids[0]}", form.dup).status_code.should eq(403)
    status.call(ids[0]).should eq("failed")

    cross = form.dup.merge!({"Origin" => "https://evil.test"})
    web_request(web, "POST", "/jobs/jobs/retry", "id=#{ids[0]}", cross).status_code.should eq(403)

    same = form.dup.merge!({"Origin" => "https://example.test"})
    response = web_request(web, "POST", "/jobs/jobs/retry", "id=#{ids[0]}&back=%2Fjobs%2Fdead", same)
    response.status_code.should eq(303)
    response.headers["Location"].should eq("/jobs/dead")
    status.call(ids[0]).should eq("ready")

    web_request(web, "POST", "/jobs/jobs/run", "id=#{ids[1]}&back=https%3A%2F%2Fevil.test", same).headers["Location"].should eq("/jobs")
    status.call(ids[1]).should eq("ready")

    web_request(web, "POST", "/jobs/jobs/discard", "id=#{ids[2]}", same)
    status.call(ids[2]).should eq("discarded")
  end

  it "pages through a list and searches it" do
    ids = (1..60).map { |id| WebSpec::MailJob.enqueue(TEST_DB, id: id.to_i64).id }
    ph = placeholders(2)
    TEST_DB.exec "UPDATE slate_jobs SET status = 'failed', error_class = 'Boom', error_message = 'quota 100% used', finished_at = #{ph[0]} WHERE id >= #{ph[1]}", Time.utc, ids[0]
    TEST_DB.exec "UPDATE slate_jobs SET error_message = 'timed out' WHERE id = #{placeholders(1)[0]}", ids[7]

    first = web_request(web, "GET", "/jobs/dead", headers: signed_in).body
    first.should contain("1–50 of 60")
    first.should contain(%(href="/jobs/dead?page=2"))
    second = web_request(web, "GET", "/jobs/dead?page=2", headers: signed_in).body
    second.should contain("51–60 of 60")
    second.should contain(%(aria-current="page">2<))
    web_request(web, "GET", "/jobs/dead?page=99", headers: signed_in).body.should contain("51–60 of 60")
    web_request(web, "GET", "/jobs/dead?error=used&page=2", headers: signed_in).body.should contain("51–59 of 59")

    found = web_request(web, "GET", "/jobs/dead?error=Timed", headers: signed_in).body
    found.should contain("1–1 of 1")
    web_request(web, "GET", "/jobs/dead?error=100%25", headers: signed_in).body.should contain("of 59")
    web_request(web, "GET", "/jobs/dead?error=1_0", headers: signed_in).body.should contain("No jobs match.")
    web_request(web, "GET", "/jobs/dead?args=%22id%22%3A42", headers: signed_in).body.should contain("1–1 of 1")
    web_request(web, "GET", "/jobs/dead?queue=other", headers: signed_in).body.should contain("No jobs match.")

    jump = web_request(web, "GET", "/jobs/dead?id=%23#{ids[3]}", headers: signed_in)
    jump.status_code.should eq(303)
    jump.headers["Location"].should eq("/jobs/jobs/#{ids[3]}")
  end

  it "acts on several selected jobs, deletes dead ones and refreshes the dashboard's tables" do
    ids = (1..4).map { |id| WebSpec::MailJob.enqueue(TEST_DB, id: id.to_i64).id }
    ph = placeholders(2)
    TEST_DB.exec "UPDATE slate_jobs SET status = 'failed', error_class = 'Boom', finished_at = #{ph[0]} WHERE id >= #{ph[1]}", Time.utc, ids[0]
    count = -> { TEST_DB.query_one("SELECT count(*) FROM slate_jobs", as: Int64) }
    same = HTTP::Headers{"Content-Type" => "application/x-www-form-urlencoded", "Origin" => "https://example.test"}.merge!(signed_in)

    page = web_request(web, "GET", "/jobs/dead", headers: signed_in).body
    page.should contain(%(form="bulk"))
    page.should contain("Delete selected")

    web_request(web, "POST", "/jobs/jobs/delete", "id=#{ids[0]}&id=#{ids[1]}&back=%2Fjobs%2Fdead", same).headers["Location"].should eq("/jobs/dead")
    count.call.should eq(2)
    web_request(web, "POST", "/jobs/jobs/delete", "id=#{ids[2]}&back=%2Fjobs%2Fjobs%2F#{ids[2]}", same).headers["Location"].should eq("/jobs/dead")
    web_request(web, "POST", "/jobs/jobs/delete", "all=1", same)
    count.call.should eq(0)

    tables = web_request(web, "GET", "/jobs/tables", headers: signed_in)
    tables.status_code.should eq(200)
    tables.body.should contain("Queues")
    tables.body.should_not contain("<html")
    web_request(web, "GET", "/jobs/tables").status_code.should eq(401)
  end
end
