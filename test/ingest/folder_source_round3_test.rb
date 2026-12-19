# frozen_string_literal: true

require "test_helper"
require "fileutils"
require "tmpdir"
require "yaml"
require_relative "../support/folder_source_fixtures"

# rook#288 round 3: replace supersede is settled before new append files are
# judged against its visits, ledger names are idempotent across mappings,
# gaps span the ledger, and pins for behaviour no other test protects.
# Synthetic rows only.
class Rook::Ingest::FolderSourceRound3Test < Minitest::Test
  F = FolderSourceFixtures
  V1 = "visits_2027-01-04.csv"

  LAB_HEADER = %w[patient_id result_date lab_code lab_system result_value result_unit].freeze
  LAB_MAPPING_YAML = <<~YAML
    name: labs
    version: "1"
    load_mode: append
    file_pattern: "labs_{period}.csv"
    columns:
      - { name: patient_id, type: text }
      - { name: result_date, type: date, format: "%Y-%m-%d" }
      - { name: lab_code, type: text }
      - { name: lab_system, type: text, codes: { "LOINC": "http://loinc.org" } }
      - { name: result_value, type: decimal }
      - { name: result_unit, type: text }
    resources:
      - kind: lab
        patient: patient_id
        date: result_date
        code: lab_code
        system: lab_system
        value: result_value
        unit: result_unit
  YAML

  def setup
    @dir = Dir.mktmpdir("folder_source_round3")
  end

  def teardown
    FileUtils.remove_entry(@dir) if @dir && File.exist?(@dir)
  end

  def run_folder(mappings, ledger: Rook::Ingest::LoadLedger.new)
    Rook::Ingest::FolderSource.new(folder: @dir, mappings: mappings, source: F::SOURCE, ledger: ledger).run
  end

  def delete(name)
    File.delete(File.join(@dir, name))
  end

  # --- N: replace supersede is decided before append files are judged ----

  def assert_supersede_then_append(replace_name)
    mappings = [ F.mapping("visits"), F.mapping(replace_name, load_mode: "replace") ]
    old_snapshot = "#{replace_name}_2027-01-04.csv"
    new_snapshot = "#{replace_name}_2027-01-11.csv"
    F.write_week(@dir, old_snapshot, "2027-01-04", patients: %w[pt-0001])
    first = run_folder(mappings)
    assert_equal :loaded, F.log_entry(first.log, old_snapshot).status

    F.write_week(@dir, new_snapshot, "2027-01-11", patients: %w[pt-0002])
    F.write_week(@dir, V1, "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings, ledger: first.ledger)

    assert_equal :loaded, F.log_entry(second.log, new_snapshot).status, replace_name
    assert_equal :loaded, F.log_entry(second.log, V1).status, replace_name
    assert_equal [ new_snapshot ], second.log.active(replace_name)
    assert_equal [ V1 ], second.log.active("visits")
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(second.each_resource.to_a)
  end

  def test_a_replace_mapping_sorting_after_the_append_one_supersedes_before_append_is_judged
    assert_supersede_then_append("zpats")
  end

  def test_a_replace_mapping_sorting_before_the_append_one_supersedes_before_append_is_judged
    assert_supersede_then_append("apats")
  end

  def test_a_restored_append_ledger_file_stays_active_when_the_replace_snapshot_holding_its_visit_is_superseded
    mappings = [ F.mapping("pats", load_mode: "replace"), F.mapping("visits") ]
    F.write_week(@dir, V1, "2027-01-04", patients: %w[pt-0001])
    first = run_folder(mappings)
    assert_equal :loaded, F.log_entry(first.log, V1).status

    held = File.binread(File.join(@dir, V1))
    delete(V1)
    F.write_week(@dir, "pats_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings, ledger: first.ledger)
    assert_equal :loaded, F.log_entry(second.log, "pats_2027-01-04.csv").status

    F.write_file(@dir, V1, held)
    F.write_week(@dir, "pats_2027-01-11.csv", "2027-01-11", patients: %w[pt-0002])
    third = run_folder(mappings, ledger: second.ledger)

    visits = F.log_entry(third.log, V1)
    assert_equal :skipped, visits.status
    assert_includes visits.reason, "already loaded"
    assert_equal [ V1 ], third.log.active("visits")
    assert_equal :loaded, F.log_entry(third.log, "pats_2027-01-11.csv").status
    assert_equal [ "pats_2027-01-11.csv" ], third.log.active("pats")
    superseded = F.log_entry(third.log, "pats_2027-01-04.csv")
    assert_equal :skipped, superseded.status
    assert_includes superseded.reason, "superseded by pats_2027-01-11.csv"
    assert_equal [ [ "Patient/pt-0001", "2027-01-04" ], [ "Patient/pt-0002", "2027-01-11" ] ],
      F.encounter_visits(third.each_resource.to_a)
  end

  # PIN
  def test_a_later_mappings_new_file_restating_a_visit_kept_by_the_superseding_snapshot_cites_it
    mappings = [ F.mapping("pats", load_mode: "replace"), F.mapping("visits") ]
    F.write_week(@dir, "pats_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001])
    first = run_folder(mappings)

    F.write_file(@dir, "pats_2027-01-11.csv",
      F.csv_text([ F.row("pt-0001", "2027-01-04"), F.row("pt-0002", "2027-01-11") ]))
    F.write_week(@dir, V1, "2027-01-04", patients: %w[pt-0001])
    second = run_folder(mappings, ledger: first.ledger)

    assert_equal :loaded, F.log_entry(second.log, "pats_2027-01-11.csv").status
    visits = F.log_entry(second.log, V1)
    assert_equal :failed, visits.status
    assert_includes visits.reason, "restates a visit already loaded from pats_2027-01-11.csv"
    assert_nil second.ledger.entry("visits", V1)
  end

  # --- O: idempotency across mappings -------------------------------------

  def test_a_file_in_the_ledger_under_another_mapping_name_fails_and_changes_nothing
    F.write_week(@dir, "enc_2027-01-04.csv", "2027-01-04", patients: %w[pt-0001])
    first = run_folder([ F.mapping("enc") ])
    assert_equal :loaded, F.log_entry(first.log, "enc_2027-01-04.csv").status

    renamed = F.mapping("encounters", file_pattern: "enc_{period}.csv")
    second = run_folder([ renamed ], ledger: first.ledger)

    entry = F.log_entry(second.log, "enc_2027-01-04.csv")
    assert_equal :failed, entry.status
    assert_includes entry.reason, "already loaded under mapping enc"
    assert_equal [], second.each_resource.to_a
    assert_equal first.ledger.to_h, second.ledger.to_h
    assert_nil second.ledger.entry("encounters", "enc_2027-01-04.csv")
  end

  # --- P: gaps span the ledger --------------------------------------------

  def test_missing_periods_span_ledger_weeks_whose_file_is_gone
    mappings = [ F.mapping("appointments") ]
    F.write_week(@dir, "appointments_2027-01-04.csv", "2027-01-04")
    first = run_folder(mappings)

    delete("appointments_2027-01-04.csv")
    F.write_week(@dir, "appointments_2027-01-18.csv", "2027-01-18")
    second = run_folder(mappings, ledger: first.ledger)
    expected = [
      { mapping: "appointments", period: Date.new(2027, 1, 4) },
      { mapping: "appointments", period: Date.new(2027, 1, 11) }
    ]
    assert_equal expected, second.log.missing_periods

    F.write_week(@dir, "appointments_2027-01-25.csv", "2027-01-25")
    third = run_folder(mappings, ledger: second.ledger)
    assert_equal expected, third.log.missing_periods
  end

  # --- R: pins ------------------------------------------------------------

  # PIN
  def test_a_lab_file_repeating_an_observation_of_an_earlier_week_fails_as_restating
    mapping = Rook::Ingest::ReportMapping.new(YAML.safe_load(LAB_MAPPING_YAML))
    lab = [ "pt-0001", "2027-01-04", "4548-4", "LOINC", "6.1", "%" ]
    F.write_file(@dir, "labs_2027-01-04.csv", F.csv_text([ lab ], header: LAB_HEADER))
    F.write_file(@dir, "labs_2027-01-11.csv",
      F.csv_text([ lab, [ "pt-0002", "2027-01-11", "4548-4", "LOINC", "5.8", "%" ] ], header: LAB_HEADER))
    run = run_folder([ mapping ])

    assert_equal :loaded, F.log_entry(run.log, "labs_2027-01-04.csv").status
    second = F.log_entry(run.log, "labs_2027-01-11.csv")
    assert_equal :failed, second.status
    assert_includes second.reason, "restates"
    assert_equal [ "labs_2027-01-04.csv" ], run.log.active("labs")
  end

  # PIN
  def test_a_replace_ledger_period_later_than_its_name_still_blocks_a_new_file_between_them
    F.write_week(@dir, "patients_2027-01-04.csv", "2027-01-04")
    ledger = F.ledger_of(F.ledger_entry(@dir, "patients", "patients_2027-01-04.csv", "2027-01-18"))
    F.write_week(@dir, "patients_2027-01-11.csv", "2027-01-11", patients: %w[pt-0002])
    run = run_folder([ F.mapping("patients", load_mode: "replace") ], ledger: ledger)

    between = F.log_entry(run.log, "patients_2027-01-11.csv")
    refute_equal :loaded, between.status
    assert_equal :skipped, between.status
    assert_includes between.reason, "superseded"
    assert_equal [], run.log.active("patients")
    assert_equal ledger.to_h, run.ledger.to_h
    assert_equal [], run.each_resource.to_a
  end

  # PIN
  def test_two_append_ledger_files_restating_each_other_fail_the_later
    F.write_week(@dir, "appointments_2027-01-04.csv", "2027-01-04")
    F.write_file(@dir, "appointments_2027-01-11.csv", F.csv_text([ F.row("pt-0001", "2027-01-04") ]))
    ledger = F.ledger_of(
      F.ledger_entry(@dir, "appointments", "appointments_2027-01-04.csv", "2027-01-04"),
      F.ledger_entry(@dir, "appointments", "appointments_2027-01-11.csv", "2027-01-11")
    )
    run = run_folder([ F.mapping("appointments") ], ledger: ledger)

    later = F.log_entry(run.log, "appointments_2027-01-11.csv")
    assert_equal :failed, later.status
    assert_includes later.reason, "restates a visit already loaded from appointments_2027-01-04.csv"
    assert_equal [ "appointments_2027-01-04.csv" ], run.log.active("appointments")
  end
end
