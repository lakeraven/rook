# frozen_string_literal: true

require "test_helper"
require "rook/runner"
require "tmpdir"
require "stringio"

# Both publishers write the same tables. The PostgreSQL tests run against a
# live database only when ROOK_RUNNER_TEST_DB names one the current user can
# create schemas in (for example "dbname=rook_site user=rook_runner"); with
# it unset they skip, and a skip is not a pass.
class Rook::Runner::PublishersTest < Minitest::Test
  TABLES = {
    "clinic_week" => [ { week_start: Date.new(2026, 11, 9), completed_visits: 12 } ],
    "file_status" => [ { source: "encounters", file: "e.csv", layout: "epic_encounter_core", status: "loaded",
                         reason: nil, rows: 12, superseded_rows: 0, earliest_date: Date.new(2026, 11, 9),
                         latest_date: Date.new(2026, 11, 15) } ]
  }.freeze

  def setup = @dir = Dir.mktmpdir("rook-publishers")
  def teardown = FileUtils.rm_rf(@dir)

  # --- config ----------------------------------------------------------------

  def test_publish_folder_is_shorthand_for_csv
    assert_instance_of Rook::Runner::CsvPublisher, config("publish_folder: out").publisher
  end

  def test_postgres_publish_defaults_to_localhost_and_rook_reporting
    publish = config("publish: { kind: postgres, dbname: rook_site }").publish
    assert_equal [ "localhost", "rook_reporting" ], publish.values_at("host", "schema")
    assert_instance_of Rook::Runner::PostgresPublisher, config("publish: { kind: postgres, dbname: rook_site }").publisher
  end

  def test_a_password_in_the_config_is_refused
    error = assert_raises(Rook::Runner::SiteConfig::ConfigError) do
      config("publish: { kind: postgres, dbname: rook_site, password: x }")
    end
    assert_includes error.message, "never put a password in the config"
  end

  def test_unknown_publish_kind_is_refused
    assert_raises(Rook::Runner::SiteConfig::ConfigError) { config("publish: { kind: sqlite, folder: out }") }
  end

  def test_publish_and_publish_folder_together_are_refused
    assert_raises(Rook::Runner::SiteConfig::ConfigError) { config("publish_folder: out\npublish: { kind: csv, folder: out }") }
  end

  # --- csv -------------------------------------------------------------------

  def test_csv_writes_schema_headers_even_for_an_empty_table
    Rook::Runner::CsvPublisher.new(folder: @dir).publish("clinic_week" => [])
    assert_equal "week_start,completed_visits\n", File.read(File.join(@dir, "current", "clinic_week.csv"))
  end

  # --- postgres --------------------------------------------------------------

  def test_postgres_publishes_typed_tables_and_appends_the_run_log
    with_database do |conn, publisher|
      publisher.publish(TABLES)
      publisher.publish(TABLES)
      publisher.append_run_log(run_row(0))
      publisher.append_run_log(run_row(1))

      assert_equal [ "2026-11-09", "12" ], conn.exec("SELECT week_start::text, completed_visits::text FROM #{@schema}.clinic_week").values.first
      assert_equal "date", conn.exec("SELECT pg_typeof(week_start)::text FROM #{@schema}.clinic_week").getvalue(0, 0)
      assert_nil conn.exec("SELECT reason FROM #{@schema}.file_status").getvalue(0, 0)
      assert_equal "2", conn.exec("SELECT count(*) FROM #{@schema}.run_log").getvalue(0, 0)
      assert_equal "1", publisher.last_run["exit_code"]
    end
  end

  def test_postgres_failed_publish_leaves_the_previous_tables
    with_database do |conn, publisher|
      publisher.publish(TABLES)
      # clinic_week is rewritten first; then file_status fails inside COPY.
      bad = { "clinic_week" => [ { week_start: Date.new(2026, 11, 16), completed_visits: 1 } ],
              "file_status" => [ TABLES["file_status"].first.merge(rows: "not a number") ] }
      assert_raises(PG::Error) { publisher.publish(bad) }
      assert_equal "2026-11-09", conn.exec("SELECT week_start::text FROM #{@schema}.clinic_week").getvalue(0, 0)
    end
  end

  def test_postgres_drops_check_tables_a_later_run_does_not_publish
    with_database do |conn, publisher|
      check = [ { week_start: Date.new(2026, 11, 9), our_all_visits: 12, our_listed_visits: 12, our_not_listed_visits: 0,
                  published_total: 12, total_check: "Match", exact_all_visits: 12, exact_not_listed_visits: 0 } ]
      publisher.publish(TABLES.merge("clinic_week_check" => check))
      publisher.publish(TABLES)
      assert_nil conn.exec_params("SELECT to_regclass($1) AS t", [ "#{@schema}.clinic_week_check" ]).getvalue(0, 0)
      refute_nil conn.exec_params("SELECT to_regclass($1) AS t", [ "#{@schema}.clinic_week" ]).getvalue(0, 0)
    end
  end

  private

  def config(publish_yaml)
    %w[encounters appointments].each { |d| FileUtils.mkdir_p(File.join(@dir, d)) }
    path = File.join(@dir, "site.yml")
    File.write(path, <<~YAML)
      site: Example Site
      sources:
        encounters: { folder: encounters, layout: epic_encounter_core }
        appointments: { folder: appointments, layout: epic_appointment_detail }
      #{publish_yaml}
    YAML
    Rook::Runner::SiteConfig.load(path)
  end

  def run_row(code)
    { started_at: "2026-12-0#{code + 1}T08:00:00Z", finished_at: "2026-12-0#{code + 1}T08:01:00Z", site: "Example Site",
      command: "load", exit_code: code, files_loaded: 2, files_rejected: code, rook_version: Rook::VERSION }
  end

  def with_database
    target = ENV["ROOK_RUNNER_TEST_DB"]
    skip "set ROOK_RUNNER_TEST_DB to run the PostgreSQL publisher against a live database" if target.to_s.empty?

    require "pg"
    conn = PG.connect(target)
    conn.exec("SET client_min_messages TO warning")
    @schema = "rook_test_#{SecureRandom.hex(4)}"
    publisher = Rook::Runner::PostgresPublisher.new(host: nil, port: nil, dbname: nil, user: nil, schema: @schema, connection: conn)
    yield conn, publisher
  ensure
    if conn
      conn.exec("DROP SCHEMA IF EXISTS #{@schema} CASCADE")
      conn.close
    end
  end
end
