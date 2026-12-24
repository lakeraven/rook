# frozen_string_literal: true

require "test_helper"
require "rook/runner"
require "tmpdir"
require "stringio"
require "minitest/mock"

# The site runner on a tiny synthetic site: two providers, two weeks.
class Rook::Runner::RunnerTest < Minitest::Test
  BANNER = "This report does not show real-time data."
  ENC_HEADER = "Contact Serial Number,MRN,Appointment Date,Appt Status,Dept ID,Department Name,Prov ID,Visit Provider"
  APPT_HEADER = "MRN,CSN,Visit Date,Dept ID,Provider/Resource,Appt Status,Appt Status,Prov ID,Total Work RVU"

  def setup
    @dir = Dir.mktmpdir("rook-runner")
    %w[encounters appointments published clinic].each { |d| FileUtils.mkdir_p(File.join(@dir, d)) }
  end

  def teardown = FileUtils.rm_rf(@dir)

  # --- layouts ---------------------------------------------------------------

  def test_shipped_layouts_load
    assert_equal %w[epic_appointment_detail epic_encounter_core published_clinic_week published_provider_week],
                 Rook::Runner::ExtractLayout.shipped.keys.sort
  end

  def test_banner_line_is_skipped_and_dates_parse
    path = write("encounters/e.csv", BANNER, ENC_HEADER, enc("C1", "11/09/2026", "Completed", "P1"))
    rows = layout("epic_encounter_core").read(path)
    assert_equal 1, rows.size
    assert_equal Date.new(2026, 11, 9), rows.first["visit_date"]
  end

  def test_renamed_column_rejects_the_file_and_names_the_column
    path = write("encounters/e.csv", ENC_HEADER.sub("Appointment Date", "Appt Dt"), enc("C1", "11/09/2026", "Completed", "P1"))
    error = assert_raises(Rook::Runner::ExtractLayout::RejectedFile) { layout("epic_encounter_core").read(path) }
    assert_includes error.message, "Appointment Date"
  end

  def test_bad_date_names_row_and_column_without_echoing_the_cell
    path = write("encounters/e.csv", ENC_HEADER, enc("C1", "11/09/2026", "Completed", "P1"), enc("C2", "SYN-SECRET", "Completed", "P1"))
    error = assert_raises(Rook::Runner::ExtractLayout::RejectedFile) { layout("epic_encounter_core").read(path) }
    assert_equal 2, error.row
    assert_equal "Appointment Date", error.column
    refute_includes error.message, "SYN-SECRET"
  end

  def test_duplicate_key_in_one_file_rejects_it
    path = write("encounters/e.csv", ENC_HEADER, enc("C1", "11/09/2026", "Completed", "P1"), enc("C1", "11/10/2026", "Completed", "P1"))
    error = assert_raises(Rook::Runner::ExtractLayout::RejectedFile) { layout("epic_encounter_core").read(path) }
    assert_includes error.message, "duplicate"
  end

  def test_first_of_two_same_named_columns_is_read
    path = write("appointments/a.csv", APPT_HEADER, appt("A1", "11/09/2026", "No Show", "P1", "", second_status: "Completed"))
    assert_equal "No Show", layout("epic_appointment_detail").read(path).first["appt_status"]
  end

  # --- weekly provider report -------------------------------------------------

  def test_weeks_start_on_monday_and_rules_count_by_status
    report = Rook::Runner::WeeklyProviderReport.new(
      encounters: [ erow("2026-11-09", "Completed", "P1"), erow("2026-11-15", "Completed", "P1"),
                    erow("2026-11-16", "Completed", "P1"), erow("2026-11-10", "Arrived", "P1") ],
      appointments: [ arow("2026-11-11", "Completed", "P1", "1.5"), arow("2026-11-12", "No Show", "P1", nil),
                      arow("2026-11-12", "Canceled", "P1", "9") ],
      rules: rules
    )
    first, second = report.provider_weeks
    assert_equal [ Date.new(2026, 11, 9), 2, 1, BigDecimal("1.5") ],
                 [ first.week_start, first.completed_visits, first.no_shows, first.work_rvus ]
    assert_equal [ Date.new(2026, 11, 16), 1 ], [ second.week_start, second.completed_visits ]
  end

  def test_comparison_hides_small_counts_but_checks_exact_values
    report = Rook::Runner::WeeklyProviderReport.new(
      encounters: Array.new(3) { erow("2026-11-09", "Completed", "P1") },
      appointments: Array.new(3) { arow("2026-11-09", "Completed", "P1", "1") },
      rules: rules
    )
    row = report.compare_providers([ pub("2026-11-09", "P1", 3, 0, "3") ]).first
    assert_equal "fewer than 11", row[:our_visits]
    assert_equal "hidden (few visits)", row[:our_rvus]
    assert_equal %w[Match Match Match], row.values_at(:visits_check, :no_shows_check, :rvus_check)
  end

  def test_changed_provider_id_differs_by_id_and_matches_by_name
    data = { encounters: Array.new(12) { erow("2026-11-09", "Completed", "P2", name: "Locum") },
             appointments: [] }
    published = [ pub("2026-11-09", "P1", 12, nil, nil, name: "Locum") ]
    by_id = Rook::Runner::WeeklyProviderReport.new(**data, rules: rules).compare_providers(published).first
    by_name = Rook::Runner::WeeklyProviderReport.new(**data, rules: rules("match_providers_by" => "name")).compare_providers(published).first
    assert_equal "Differs", by_id[:visits_check]
    assert_equal "Match", by_name[:visits_check]
    assert_equal "no published number", by_name[:no_shows_check]
  end

  # --- command line -------------------------------------------------------------

  def test_clean_load_exits_0_and_publishes_tables
    seed_site
    code, out = cli("load")
    assert_equal 0, code, out
    current = File.join(@dir, "out", "current")
    assert_equal %w[clinic_week.csv clinic_week_check.csv file_status.csv provider_week.csv provider_week_check.csv],
                 Dir.children(current).sort
    assert_includes out, "visits: 1 of 1 match"
    assert_path_exists File.join(@dir, "out", "run_log.csv")
  end

  def test_check_publishes_nothing
    seed_site
    code, = cli("check")
    assert_equal 0, code
    refute_path_exists File.join(@dir, "out")
  end

  def test_one_rejected_file_exits_1_and_keeps_the_rest
    seed_site
    write("appointments/z_bad.csv", APPT_HEADER.sub("Visit Date", "Visit Dt"), appt("A9", "11/09/2026", "Completed", "P1", "1"))
    code, out = cli("load")
    assert_equal 1, code
    assert_includes out, "rejected appointments/z_bad.csv: missing column \"Visit Date\""
  end

  def test_nothing_loaded_exits_2_and_leaves_previous_tables
    seed_site
    assert_equal 0, cli("load").first
    File.write(File.join(@dir, "encounters", "e.csv"), "not,the,header\n")
    code, out = cli("load")
    assert_equal 2, code
    assert_includes out, "previous tables are unchanged"
    assert_path_exists File.join(@dir, "out", "current", "provider_week.csv")
  end

  def test_missing_config_exits_3
    code, = Rook::Runner::CLI.new(out: StringIO.new, err: StringIO.new).run([ "load", File.join(@dir, "none.yml") ])
    assert_equal 3, code
  end

  def test_unknown_layout_is_a_configuration_error
    seed_site
    File.write(File.join(@dir, "site.yml"), File.read(File.join(@dir, "site.yml")).sub("epic_encounter_core", "nope"))
    err = StringIO.new
    code = Rook::Runner::CLI.new(out: StringIO.new, err: err).run([ "load", File.join(@dir, "site.yml") ])
    assert_equal 3, code
    assert_includes err.string, "unknown layout"
  end

  # --- failure paths ---------------------------------------------------------

  def test_a_row_cut_short_rejects_the_file_and_names_the_row
    path = write("encounters/e.csv", ENC_HEADER, enc("C1", "11/09/2026", "Completed", "P1"), "C2,SYN0002,11/09/2026,Completed")
    error = assert_raises(Rook::Runner::ExtractLayout::RejectedFile) { layout("epic_encounter_core").read(path) }
    assert_equal 2, error.row
    assert_includes error.message, "fewer cells than the header"
  end

  def test_a_byte_neither_utf8_nor_windows_1252_rejects_only_that_file
    seed_site
    File.binwrite(File.join(@dir, "encounters/z.csv"), "#{ENC_HEADER}
C99,SYN0001,11/10/2026,Completed,D1,Dept \x81,P1,X\n".b)
    code, out = cli("load")
    assert_equal Rook::Runner::CLI::PARTIAL, code
    assert_match(%r{rejected encounters/z.csv: the file is not UTF-8 or Windows-1252}, out)
  end

  def test_blank_provider_ids_stay_separate_providers
    report = Rook::Runner::WeeklyProviderReport.new(
      encounters: [ erow("2026-11-09", "Completed", nil, name: "Provider, A"), erow("2026-11-09", "Completed", nil, name: "Provider, B"),
                    erow("2026-11-10", "Completed", nil, name: "Provider, B") ],
      appointments: [], rules: rules("match_providers_by" => "name")
    )
    assert_equal [ [ "Provider, A", 1 ], [ "Provider, B", 2 ] ], report.provider_weeks.map { |r| [ r.provider_name, r.completed_visits ] }.sort
    checks = report.compare_providers([ pub("2026-11-09", nil, 1, 0, nil, name: "Provider, A"), pub("2026-11-09", nil, 2, 0, nil, name: "Provider, B") ])
    assert_equal [ "Match", "Match" ], checks.map { |c| c[:visits_check] }
  end

  def test_a_source_without_a_folder_is_a_configuration_error
    seed_site
    File.write(File.join(@dir, "site.yml"), File.read(File.join(@dir, "site.yml")).sub("{ folder: appointments,", "{ fodler: appointments,"))
    code, out = cli("check")
    assert_equal Rook::Runner::CLI::CONFIG_ERROR, code
    assert_includes out, "sources.appointments"
  end

  def test_a_non_numeric_rvu_tolerance_is_a_configuration_error
    seed_site
    File.write(File.join(@dir, "site.yml"), File.read(File.join(@dir, "site.yml")) + "rules: { rvu_tolerance: lots }\n")
    code, out = cli("load")
    assert_equal Rook::Runner::CLI::CONFIG_ERROR, code
    assert_includes out, "rules.rvu_tolerance"
  end

  def test_an_unexpected_error_exits_failed_not_partial
    seed_site
    File.write(File.join(@dir, "site.yml"),
               File.read(File.join(@dir, "site.yml")).sub("publish_folder: out", "publish: { kind: postgres, host: 127.0.0.1, port: 1, dbname: none }"))
    code, out = cli("status")
    assert_equal Rook::Runner::CLI::FAILED, code
    assert_includes out, "status failed"
  end

  def test_a_failed_swap_puts_the_previous_tables_back
    seed_site
    assert_equal 0, cli("load").first
    before = File.read(File.join(@dir, "out/current/provider_week.csv"))
    real = File.method(:rename)
    calls = 0
    fail_second = lambda do |from, to|
      calls += 1
      raise Errno::EACCES, to if calls == 2

      real.call(from, to)
    end
    code = File.stub(:rename, fail_second) { cli("load").first }
    assert_equal Rook::Runner::CLI::FAILED, code
    assert_equal before, File.read(File.join(@dir, "out/current/provider_week.csv"))
    assert_empty Dir.glob(File.join(@dir, "out/.previous-*"))
  end

  def test_a_run_log_failure_after_publish_does_not_claim_nothing_changed
    seed_site
    FileUtils.mkdir_p(File.join(@dir, "out/run_log.csv"))
    code, out = cli("load")
    assert_equal Rook::Runner::CLI::OK, code
    assert File.exist?(File.join(@dir, "out/current/provider_week.csv"))
    assert_includes out, "the run log could not be written"
    refute_includes out, "previous tables are unchanged"
  end

  private

  def layout(name) = Rook::Runner::ExtractLayout.shipped.fetch(name)

  def rules(extra = {}) = Rook::Runner::SiteConfig::RULE_DEFAULTS.merge(extra)

  def write(rel, *lines)
    path = File.join(@dir, rel)
    File.write(path, lines.join("\n") + "\n")
    path
  end

  def enc(csn, date, status, prov, name: "Provider, Example") = [ csn, "SYN0001", date, status, "D1", "Example Dept", prov, %("#{name}") ].join(",")

  def appt(csn, date, status, prov, rvu, second_status: nil) =
    [ "SYN0001", csn, date, "D1", %("Provider, Example"), status, second_status || status, prov, rvu ].join(",")

  def erow(date, status, prov, name: "Provider, Example") =
    { "visit_date" => Date.parse(date), "appt_status" => status, "provider_id" => prov, "provider_name" => name, "department" => "Example Dept" }

  def arow(date, status, prov, rvu) =
    { "visit_date" => Date.parse(date), "appt_status" => status, "provider_id" => prov, "provider_name" => "Provider, Example",
      "work_rvu" => rvu && BigDecimal(rvu) }

  def pub(week, prov, visits, no_shows, rvus, name: "Provider, Example") =
    { "week_start" => Date.parse(week), "provider_id" => prov, "provider_name" => name,
      "completed_visits" => visits && BigDecimal(visits.to_s), "no_shows" => no_shows && BigDecimal(no_shows.to_s),
      "work_rvus" => rvus && BigDecimal(rvus) }

  def seed_site
    write("encounters/e.csv", BANNER, ENC_HEADER, *Array.new(12) { |i| enc("C#{i}", "11/10/2026", "Completed", "P1") })
    write("appointments/a.csv", BANNER, APPT_HEADER, *Array.new(12) { |i| appt("A#{i}", "11/10/2026", "Completed", "P1", "1.25") })
    write("published/p.csv", "Week start,Prov ID,Provider,Completed visits,No-shows,Work RVUs", %(2026-11-09,P1,"Provider, Example",12,0,15))
    write("clinic/c.csv", "Week start,Completed visits", "2026-11-09,12")
    File.write(File.join(@dir, "site.yml"), <<~YAML)
      site: Example Site
      sources:
        encounters: { folder: encounters, layout: epic_encounter_core }
        appointments: { folder: appointments, layout: epic_appointment_detail }
        published_provider_week: { folder: published, layout: published_provider_week }
        published_clinic_week: { folder: clinic, layout: published_clinic_week }
      publish_folder: out
    YAML
  end

  def cli(command)
    out = StringIO.new
    code = Rook::Runner::CLI.new(out: out, err: out).run([ command, File.join(@dir, "site.yml") ])
    [ code, out.string ]
  end
end
