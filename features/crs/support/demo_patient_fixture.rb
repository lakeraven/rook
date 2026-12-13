# frozen_string_literal: true

require "date"

# Synthetic ingest-seam resources for the CRS §1.2.1 DEMO exclusion specs
# (Minitest and Cucumber share them). Every patient built here meets the
# User Pop Diabetic denominator for 2025, the 18+ Depression Screening
# denominator and the Controlling High Blood Pressure denominator, so only
# the DEMO facts (name, DPST extension) differ between cases.
module DemoPatientFixture
  PERIOD = Date.new(2025, 1, 1)..Date.new(2025, 12, 31)

  # Literal on purpose: the fixture must build before the constant exists.
  DEMO_EXT_URL = "https://terminology.lakeraven.com/StructureDefinition/rpms-demo-patient"
  BENEFICIARY_EXT_URL = "https://terminology.lakeraven.com/StructureDefinition/ihs-beneficiary-class"
  GPRA_COMMUNITY_EXT_URL = "https://terminology.lakeraven.com/StructureDefinition/gpra-community"
  CLINIC_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-clinic-code"
  ACT_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
  CONDITION_CATEGORY = "http://terminology.hl7.org/CodeSystem/condition-category"
  ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"

  ORDINARY_NAME = "TESTFAMILY,ALPHA"
  DEMO_NAME = "DEMO,PATIENT"
  ABSENT = Object.new.freeze

  VISIT_DATES = [ Date.new(2025, 3, 1), Date.new(2025, 6, 1) ].freeze
  POV_DATES = [ Date.new(2024, 6, 1), Date.new(2025, 3, 1) ].freeze

  module_function

  def demo_extension(value)
    { "url" => DEMO_EXT_URL, "valueBoolean" => value }
  end

  # +demo+: ABSENT leaves the DPST extension off; anything else becomes its
  # valueBoolean. +demo_extensions+ overrides that with raw entries.
  def qualifying_patient(id, name: ORDINARY_NAME, demo: ABSENT, demo_extensions: nil)
    extra = demo_extensions || (demo.equal?(ABSENT) ? [] : [ demo_extension(demo) ])
    [ patient(id, name, extra), *encounters(id), *diabetes_povs(id), hypertension_pov(id) ]
  end

  def patient(id, name, extra_extensions)
    resource = {
      "resourceType" => "Patient",
      "id" => id,
      "gender" => "female",
      "birthDate" => "1970-01-15",
      "extension" => [
        { "url" => BENEFICIARY_EXT_URL, "valueCode" => "01" },
        { "url" => GPRA_COMMUNITY_EXT_URL, "valueBoolean" => true },
        *extra_extensions
      ]
    }
    resource["name"] = [ { "text" => name } ] if name
    resource
  end

  def encounters(id)
    VISIT_DATES.each_with_index.map do |date, index|
      {
        "resourceType" => "Encounter",
        "id" => "enc-#{id}-#{index + 1}",
        "status" => "finished",
        "class" => { "system" => ACT_SYSTEM, "code" => "AMB" },
        "type" => [ { "coding" => [ { "system" => CLINIC_SYSTEM, "code" => "01" } ] } ],
        "subject" => { "reference" => "Patient/#{id}" },
        "period" => { "start" => date.iso8601 }
      }
    end
  end

  def diabetes_povs(id)
    POV_DATES.each_with_index.map do |date, index|
      pov(id, "dm-#{index + 1}", "E11.9", date)
    end
  end

  def hypertension_pov(id)
    pov(id, "htn", "I10", VISIT_DATES.first)
  end

  def pov(id, suffix, code, date)
    {
      "resourceType" => "Condition",
      "id" => "pov-#{id}-#{suffix}",
      "category" => [ { "coding" => [ { "system" => CONDITION_CATEGORY, "code" => "encounter-diagnosis" } ] } ],
      "code" => { "coding" => [ { "system" => ICD10, "code" => code } ] },
      "subject" => { "reference" => "Patient/#{id}" },
      "recordedDate" => date.iso8601
    }
  end
end
