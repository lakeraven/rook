# frozen_string_literal: true

require "date"
require "rook/site_profile"
require "rook/crs/terminology"
require "rook/crs/national_gpra_report"

# Synthetic GPRA diabetic patients whose Encounters carry only a site
# department code, for reports built through a site profile (rook#173).
# Invented ids and department codes only.
module SiteProfileReportSupport
  FIXTURE_PROFILE = File.expand_path("../fixtures/site_profiles/synthetic_site.yml", __dir__).freeze
  DEPARTMENT_SYSTEM = "https://example.org/synthetic-site/department"
  CONDITION_CATEGORY = "http://terminology.hl7.org/CodeSystem/condition-category"
  PERIOD = (Date.new(2025, 1, 1)..Date.new(2025, 12, 31)).freeze
  # Two visits in the period. The Problem List entry is the diabetes
  # evidence before it.
  VISIT_DATES = [ Date.new(2025, 6, 1), Date.new(2025, 9, 1) ].freeze
  EXTRA_VISIT_DATE = Date.new(2025, 10, 1)
  POOR = "Poor Glycemic Control"
  GOOD = "Good Glycemic Control"
  DEP18 = "Depression Screening 18+"
  NO_A1C_LIST = "diabetic patients without a documented A1c"
  CANONICAL_LABELS = [
    POOR, GOOD, "Controlling High Blood Pressure", "Depression Screening 12-17", DEP18
  ].freeze
  ALL_LABELS = ([ "Diabetes: Glycemic Control" ] + CANONICAL_LABELS).freeze

  Source = Struct.new(:id, :platform)

  def fixture_profile
    Rook::SiteProfile.load(FIXTURE_PROFILE)
  end

  # A qualifying GPRA diabetic patient: Beneficiary 01, GPRA community, not
  # a DEMO patient (rpms-demo-patient false; CRS 26.0 §1.2.1), a diabetes POV on both visits, a diabetes Problem List entry, and an A1c
  # result unless +a1c+ is nil. +departments+ gives the site department of
  # the two visits in the period; +extra+ adds further Encounters as
  # [department, status] pairs on EXTRA_VISIT_DATE (a nil department leaves
  # the Encounter with no site code).
  def gpra_diabetic(id, departments:, a1c: 7.2, extra: [])
    visits = VISIT_DATES.zip(departments)
    encounters = visits.each_with_index.map do |(date, department), index|
      department_encounter(id, index + 1, date, department)
    end
    extras = extra.each_with_index.map do |(department, status), index|
      department_encounter(id, visits.size + index + 1, EXTRA_VISIT_DATE, department, status: status)
    end
    [ patient_resource(id), *encounters, *extras, *diabetes_conditions(id), *a1c_observations(id, a1c) ]
  end

  def patient_resource(id)
    {
      "resourceType" => "Patient",
      "id" => id,
      "name" => [ { "text" => "ZZTEST,#{id}" } ],
      "gender" => "female",
      "birthDate" => "1970-01-15",
      "extension" => [
        { "url" => Rook::Crs::Terminology::IHS_BENEFICIARY_EXT, "valueCode" => "01" },
        { "url" => Rook::Crs::Terminology::GPRA_COMMUNITY_EXT, "valueBoolean" => true },
        { "url" => Rook::Crs::Terminology::DEMO_PATIENT_EXT, "valueBoolean" => false }
      ]
    }
  end

  def department_encounter(patient_id, number, date, department, status: "finished")
    encounter = {
      "resourceType" => "Encounter",
      "id" => "enc-#{patient_id}-#{number}",
      "status" => status,
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "period" => { "start" => date.iso8601 }
    }
    return encounter if department.nil?

    encounter.merge("serviceType" => { "coding" => [ { "system" => DEPARTMENT_SYSTEM, "code" => department } ] })
  end

  # Six patients, in this resource order:
  #   P-MAP    all visits mapped, A1c 7.2
  #   P-UND    both visits at an unmapped department (would silently fall OUT)
  #   P-NOA1C  all visits mapped, no A1c (on the no-A1c list)
  #   P-MIX    two mapped visits, no A1c, plus three undetermined visits
  #            (would otherwise be IN, and on the no-A1c list)
  #   P-CAN    two mapped visits, A1c 9.5, plus a cancelled unmapped visit
  #   P-EIE    two mapped visits, plus an entered-in-error unmapped visit
  MAPPED = %w[DEPT-FM DEPT-FM].freeze
  UNDETERMINED_IDS = %w[P-UND P-MIX].freeze
  DETERMINED_IDS = %w[P-MAP P-NOA1C P-CAN P-EIE].freeze

  def mixed_population
    [
      *gpra_diabetic("P-MAP", departments: MAPPED),
      *gpra_diabetic("P-UND", departments: %w[DEPT-XX DEPT-XX]),
      *gpra_diabetic("P-NOA1C", departments: MAPPED, a1c: nil),
      *gpra_diabetic("P-MIX", departments: MAPPED, a1c: nil,
                              extra: [ [ "DEPT-XX", "finished" ], [ "DEPT-IH", "finished" ], [ nil, "finished" ] ]),
      *gpra_diabetic("P-CAN", departments: MAPPED, a1c: 9.5, extra: [ [ "DEPT-XX", "cancelled" ] ]),
      *gpra_diabetic("P-EIE", departments: MAPPED, extra: [ [ "DEPT-XX", "entered-in-error" ] ])
    ]
  end

  # What the profile reports for +mixed_population+, cancelled and
  # entered-in-error Encounters included (the profile counts Encounters).
  def mixed_population_undetermined
    [
      Rook::SiteProfile::Undetermined.new(code: "DEPT-IH", reason: "no canonical service category", count: 1),
      Rook::SiteProfile::Undetermined.new(code: nil, reason: "no site code", count: 1),
      Rook::SiteProfile::Undetermined.new(code: "DEPT-XX", reason: "unmapped", count: 5)
    ]
  end

  # Memberships of +mixed_population+ with P-UND and P-MIX held out.
  def mixed_population_memberships
    {
      POOR => { denominator: DETERMINED_IDS, numerator: %w[P-CAN] },
      GOOD => { denominator: DETERMINED_IDS, numerator: %w[P-MAP P-EIE] },
      "Controlling High Blood Pressure" => { denominator: [], numerator: [] },
      "Depression Screening 12-17" => { denominator: [], numerator: [] },
      DEP18 => { denominator: DETERMINED_IDS, numerator: [] }
    }
  end

  def mapped_only_population
    [ *gpra_diabetic("P-MAP", departments: MAPPED), *gpra_diabetic("P-NOA1C", departments: MAPPED, a1c: nil) ]
  end

  def diabetes_conditions(patient_id)
    code = { "coding" => [ { "system" => Rook::Crs::Terminology::ICD10, "code" => "E11.9" } ] }
    povs = VISIT_DATES.each_with_index.map do |date, index|
      {
        "resourceType" => "Condition",
        "id" => "pov-#{patient_id}-#{index + 1}",
        "category" => [ { "coding" => [ { "system" => CONDITION_CATEGORY, "code" => "encounter-diagnosis" } ] } ],
        "code" => code,
        "subject" => { "reference" => "Patient/#{patient_id}" },
        "encounter" => { "reference" => "Encounter/enc-#{patient_id}-#{index + 1}" },
        "recordedDate" => date.iso8601
      }
    end
    problem = {
      "resourceType" => "Condition",
      "id" => "pl-#{patient_id}",
      "clinicalStatus" => { "coding" => [ { "code" => "active" } ] },
      "category" => [ { "coding" => [ { "system" => CONDITION_CATEGORY, "code" => "problem-list-item" } ] } ],
      "code" => code,
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "recordedDate" => "2014-01-01",
      "onsetDateTime" => "2014-01-01"
    }
    [ *povs, problem ]
  end

  def a1c_observations(patient_id, value)
    return [] if value.nil?

    [ {
      "resourceType" => "Observation",
      "id" => "a1c-#{patient_id}",
      "status" => "final",
      "code" => { "coding" => [ { "system" => Rook::Crs::Terminology::LOINC, "code" => "4548-4" } ] },
      "subject" => { "reference" => "Patient/#{patient_id}" },
      "effectiveDateTime" => VISIT_DATES.last.iso8601,
      "valueQuantity" => { "value" => value, "unit" => "%" }
    } ]
  end

  def report_sources
    [ Source.new("synthetic-site", "rpms") ]
  end

  # A complete, crs-sourced parity table whose counts are exactly those of
  # +report+: every measure with a positive denominator verifies against it.
  def verifying_parity_table(report)
    {
      "complete" => true,
      "incomplete_reasons" => [],
      "golden_master" => { "source" => "crs" },
      "period" => { "start" => PERIOD.first.iso8601, "end" => PERIOD.last.iso8601 },
      "platforms" => [ "rpms" ],
      "measures" => report.results.map { |result| verifying_row(report, result) }
    }
  end

  def verifying_row(report, result)
    counts = { "numerator" => result.numerator, "denominator" => result.denominator, "exclusion" => nil }
    cell = counts.merge("status" => "determined", "mismatch_count" => 0, "mismatches" => [])
    { "measure" => report.parity_label(result), "golden" => counts, "cells" => { "rpms" => cell } }
  end
end
