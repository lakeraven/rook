# frozen_string_literal: true

# DEMO / REFERENCE ASSET — NOT the production measure engine.
#
# Deterministic generator for the fourth synthetic population: an Oracle
# Health-labelled FHIR R4 Bulk Data source. Run once to (re)produce the
# committed NDJSON fixtures:
#
#   lib/rook/demo/fixtures/cerner/primary_fhir/{Patient,Encounter,Condition,Observation}.ndjson
#   lib/rook/demo/fixtures/cerner/supplemental/{Observation,Coverage}.ndjson
#
# Usage:
#   ruby examples/generate_cerner_population.rb
#
# Oracle Health-labelled synthetic source with different synthetic patients
# from the RPMS, Epic, and Greenway sets, using the same US Core R4 content
# as those sets. "Oracle Health" is the platform label (descriptor token
# :cerner). CRS registration and visit facts follow docs/measures/fhir-mapping.md
# so Rook::Crs::NationalGpraReport can count the same resources the demo
# flattener reads. No tribal-affiliation extension. Every resource id is
# prefixed cerner- so a combined ingest of all four sets never collides.
#
# The population contains NO real PHI and no real facility or partner names:
# family names are coined syllables, demographics are synthetic, and
# identifier systems use the 2.999 example-OID arc.
#
# Counts are hand-authored (patients C01..C24 below; period
# 2025-01-01..2025-12-31). See test/demo/cerner_population_counts_test.rb.
#
# Demo UDS and demo GPRA share the UDS/eCQM logic:
#   Diabetes: HbA1c Poor Control (>9%)  -> denom  9, numerator  5
#   Controlling High Blood Pressure     -> denom 10, numerator  7
#   Depression Screening (age 12+)      -> denom 23, numerator 14
#
# CRS National GPRA (Rook::Crs::NationalGpraReport):
#   Poor Glycemic Control               -> denom  6, numerator  2
#   Good Glycemic Control               -> denom  6, numerator  2
#   Controlling High Blood Pressure     -> denom  6, numerator  3
#   Depression Screening 12-17          -> denom  2, numerator  1
#   Depression Screening 18+            -> denom 18, numerator 11
#
# Deliberate non-qualifiers, so the CRS populations are not everyone:
#   C16 outside the GPRA community; C17 beneficiary class 99 (not 01);
#   C07 only one visit in the period (its A1c and PHQ-9 hang on that
#   visit); C08 diabetes first recorded during the period; C13 hypertension
#   before the CRS lookback; C14 ESRD; C15 pregnant; C21 under 12.
#   C20 is calendar age 12 at period end and CRS age 11 at period start,
#   so Depression Screening 12-17 does not include C20.

require "json"
require "date"

PERIOD_END = Date.new(2025, 12, 31)

# Code systems copied from Rook::Crs::Terminology and the US Core profiles
# the other fixture sets use. The chart-number system is the 2.999 example
# arc — deliberately not a real assigning authority.
ICD10 = "http://hl7.org/fhir/sid/icd-10-cm"
SNOMED = "http://snomed.info/sct"
LOINC = "http://loinc.org"
ACT_CODE_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
CLINIC_CODE_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-clinic-code"
BENEFICIARY_EXT = "https://terminology.lakeraven.com/StructureDefinition/ihs-beneficiary-class"
GPRA_COMMUNITY_EXT = "https://terminology.lakeraven.com/StructureDefinition/gpra-community"
CHART_SYSTEM = "urn:oid:2.999.8801.4"

DM_ICD10 = { system: ICD10, code: "E11.9",
            display: "Type 2 diabetes mellitus without complications" }.freeze
DM_SNOMED = { system: SNOMED, code: "44054006",
             display: "Type 2 diabetes mellitus" }.freeze
HTN_ICD10 = { system: ICD10, code: "I10",
             display: "Essential (primary) hypertension" }.freeze
HTN_SNOMED = { system: SNOMED, code: "38341003",
              display: "Hypertensive disorder" }.freeze
ESRD_ICD10 = { system: ICD10, code: "N18.6",
              display: "End stage renal disease" }.freeze
DM_CODINGS = [ DM_ICD10, DM_SNOMED ].freeze
HTN_CODINGS = [ HTN_ICD10, HTN_SNOMED ].freeze

HBA1C_LOINC = { system: LOINC, code: "4548-4",
               display: "Hemoglobin A1c/Hemoglobin.total in Blood" }.freeze
BP_LOINC = { system: LOINC, code: "85354-9",
            display: "Blood pressure panel with all children optional" }.freeze
SYS_LOINC = { system: LOINC, code: "8480-6", display: "Systolic blood pressure" }.freeze
DIA_LOINC = { system: LOINC, code: "8462-4", display: "Diastolic blood pressure" }.freeze
PHQ9_LOINC = { system: LOINC, code: "44261-6",
              display: "Patient Health Questionnaire 9 item (PHQ-9) total score" }.freeze
PREGNANCY_LOINC = { system: LOINC, code: "82810-3", display: "Pregnancy status" }.freeze
PREGNANT_SNOMED = { system: SNOMED, code: "77386006", display: "Pregnant" }.freeze

# OMB race categories. Beneficiary class 01 is American Indian or Alaska
# Native; any other class keeps White.
OMB_RACE = {
  "1002-5" => "American Indian or Alaska Native",
  "2106-3" => "White"
}.freeze

LAST_UPDATED = "2026-02-01T12:00:00Z"

# Two ambulatory visits inside the report period, plus the dates the CRS
# facts hang on. Established diabetes is a problem-list onset before the
# period; a new diagnosis is a purpose-of-visit during the period.
# A1c, PHQ-9, and pregnancy hang on VISIT_DATES[0] — a routine visit every
# patient already has — and reference that Encounter. BP hangs on the
# patient's last routine visit (the same day when there is only one).
VISIT_DATES = [ "2025-03-10", "2025-09-10" ].freeze
ESTABLISHED_DM_DATE = "2019-06-15"
NEW_DM_DATE = "2025-04-01"
HTN_IN_WINDOW_DATE = "2025-06-15"
HTN_BEFORE_WINDOW_DATE = "2023-05-01"
ESRD_DATE = "2020-02-02"

# Placeholder family names (coined syllables) — obviously synthetic, no
# real-person, ethnic, tribal, or place connotation. Distinct from the
# NATO-phonetic (RPMS), constellation (Epic), and tree-genus (Greenway) sets.
FAMILY = %w[
  Blixet Crindle Draffle Flimpox Glompet Huzzle Jorble Keffle
  Lorpnet Mibble Narpox Oblent Plimzat Quorble Snorple Trovvet
  Vexlot Womzle Xindle Yorple Zindle Quindle Sloffet Frobnitz
].freeze

def cerner_id(kind, seq)
  format("cerner-%s-%03d", kind, seq)
end

def birthdate_for_age(age)
  Date.new(PERIOD_END.year - age, 7, 1).to_s
end

def omb_race(beneficiary)
  code = beneficiary == "01" ? "1002-5" : "2106-3"
  [ code, OMB_RACE.fetch(code) ]
end

def patient_resource(seq:, gender:, age:, beneficiary:, community:)
  race_code, race_text = omb_race(beneficiary)
  {
    resourceType: "Patient",
    id: cerner_id("pt", seq),
    meta: { profile: [ "http://hl7.org/fhir/us/core/StructureDefinition/us-core-patient" ],
           lastUpdated: LAST_UPDATED },
    identifier: [ {
      use: "usual",
      type: { coding: [ { system: "http://terminology.hl7.org/CodeSystem/v2-0203", code: "MR" } ],
             text: "Chart Number" },
      system: CHART_SYSTEM,
      value: format("%07d", 8_800_000 + seq)
    } ],
    extension: [
      { url: "http://hl7.org/fhir/us/core/StructureDefinition/us-core-race",
       extension: [
         { url: "ombCategory",
          valueCoding: { system: "urn:oid:2.16.840.1.113883.6.238",
                        code: race_code, display: race_text } },
         { url: "text", valueString: race_text }
       ] },
      { url: "http://hl7.org/fhir/us/core/StructureDefinition/us-core-ethnicity",
       extension: [
         { url: "ombCategory",
          valueCoding: { system: "urn:oid:2.16.840.1.113883.6.238",
                        code: "2186-5", display: "Not Hispanic or Latino" } },
         { url: "text", valueString: "Not Hispanic or Latino" }
       ] },
      { url: "http://hl7.org/fhir/us/core/StructureDefinition/us-core-birthsex",
       valueCode: gender == "female" ? "F" : "M" },
      { url: BENEFICIARY_EXT, valueCode: beneficiary },
      { url: GPRA_COMMUNITY_EXT, valueBoolean: community }
    ],
    name: [ { use: "official", family: FAMILY[seq - 1], given: [ "Avery" ] } ],
    gender: gender,
    birthDate: birthdate_for_age(age)
  }
end

def encounter_resource(patient_id:, seq:, date:)
  {
    resourceType: "Encounter",
    id: cerner_id("enc", seq),
    status: "finished",
    class: { system: ACT_CODE_SYSTEM, code: "AMB" },
    type: [ { coding: [ { system: CLINIC_CODE_SYSTEM, code: "01" } ] } ],
    subject: { reference: "Patient/#{patient_id}" },
    period: { start: date }
  }
end

def pov_condition(patient_id:, seq:, encounter_id:, codings:, text:, date:)
  {
    resourceType: "Condition",
    id: cerner_id("cond", seq),
    meta: { profile: [ "http://hl7.org/fhir/us/core/StructureDefinition/us-core-condition-encounter-diagnosis" ],
           lastUpdated: LAST_UPDATED },
    clinicalStatus: { coding: [ { system: "http://terminology.hl7.org/CodeSystem/condition-clinical",
                               code: "active" } ] },
    verificationStatus: { coding: [ { system: "http://terminology.hl7.org/CodeSystem/condition-ver-status",
                                   code: "confirmed" } ] },
    category: [ { coding: [ { system: "http://terminology.hl7.org/CodeSystem/condition-category",
                          code: "encounter-diagnosis", display: "Encounter Diagnosis" } ] } ],
    code: { coding: codings, text: text },
    subject: { reference: "Patient/#{patient_id}" },
    encounter: { reference: "Encounter/#{encounter_id}" },
    recordedDate: date
  }
end

def problem_list_condition(patient_id:, seq:, codings:, text:, date:)
  {
    resourceType: "Condition",
    id: cerner_id("cond", seq),
    meta: { profile: [ "http://hl7.org/fhir/us/core/StructureDefinition/us-core-condition-problems-health-concerns" ],
           lastUpdated: LAST_UPDATED },
    clinicalStatus: { coding: [ { system: "http://terminology.hl7.org/CodeSystem/condition-clinical",
                               code: "active" } ] },
    verificationStatus: { coding: [ { system: "http://terminology.hl7.org/CodeSystem/condition-ver-status",
                                   code: "confirmed" } ] },
    category: [ { coding: [ { system: "http://terminology.hl7.org/CodeSystem/condition-category",
                          code: "problem-list-item", display: "Problem List Item" } ] } ],
    code: { coding: codings, text: text },
    subject: { reference: "Patient/#{patient_id}" },
    recordedDate: date,
    onsetDateTime: date
  }
end

def hba1c_resource(patient_id:, seq:, value:, encounter_id:, date:)
  {
    resourceType: "Observation",
    id: cerner_id("obs-a1c", seq),
    meta: { profile: [ "http://hl7.org/fhir/us/core/StructureDefinition/us-core-observation-lab" ],
           lastUpdated: LAST_UPDATED },
    status: "final",
    category: [ { coding: [ { system: "http://terminology.hl7.org/CodeSystem/observation-category",
                          code: "laboratory" } ] } ],
    code: { coding: [ HBA1C_LOINC ], text: "Hemoglobin A1c" },
    subject: { reference: "Patient/#{patient_id}" },
    encounter: { reference: "Encounter/#{encounter_id}" },
    effectiveDateTime: "#{date}T09:00:00Z",
    issued: "#{date}T09:00:00Z",
    valueQuantity: { value: value, unit: "%", system: "http://unitsofmeasure.org", code: "%" }
  }
end

def bp_resource(patient_id:, seq:, encounter_id:, systolic:, diastolic:, date:)
  {
    resourceType: "Observation",
    id: cerner_id("obs-bp", seq),
    meta: { profile: [ "http://hl7.org/fhir/us/core/StructureDefinition/us-core-blood-pressure" ],
           lastUpdated: LAST_UPDATED },
    status: "final",
    category: [ { coding: [ { system: "http://terminology.hl7.org/CodeSystem/observation-category",
                          code: "vital-signs" } ] } ],
    code: { coding: [ BP_LOINC ], text: "BP" },
    subject: { reference: "Patient/#{patient_id}" },
    encounter: { reference: "Encounter/#{encounter_id}" },
    effectiveDateTime: "#{date}T15:20:00Z",
    component: [
      { code: { coding: [ SYS_LOINC ] },
       valueQuantity: { value: systolic, unit: "mm[Hg]", system: "http://unitsofmeasure.org", code: "mm[Hg]" } },
      { code: { coding: [ DIA_LOINC ] },
       valueQuantity: { value: diastolic, unit: "mm[Hg]", system: "http://unitsofmeasure.org", code: "mm[Hg]" } }
    ]
  }
end

def phq9_resource(patient_id:, seq:, score:, encounter_id:, date:)
  {
    resourceType: "Observation",
    id: cerner_id("obs-phq", seq),
    meta: { profile: [ "http://hl7.org/fhir/us/core/StructureDefinition/us-core-observation-survey" ],
           lastUpdated: LAST_UPDATED },
    status: "final",
    category: [ { coding: [ { system: "http://terminology.hl7.org/CodeSystem/observation-category",
                          code: "survey" } ] } ],
    code: { coding: [ PHQ9_LOINC ], text: "PHQ-9" },
    subject: { reference: "Patient/#{patient_id}" },
    encounter: { reference: "Encounter/#{encounter_id}" },
    effectiveDateTime: "#{date}T11:00:00Z",
    valueQuantity: { value: score, unit: "{score}", system: "http://unitsofmeasure.org", code: "{score}" }
  }
end

def pregnancy_resource(patient_id:, seq:, encounter_id:, date:)
  {
    resourceType: "Observation",
    id: cerner_id("obs-preg", seq),
    status: "final",
    code: { coding: [ PREGNANCY_LOINC ], text: "Pregnancy status" },
    subject: { reference: "Patient/#{patient_id}" },
    encounter: { reference: "Encounter/#{encounter_id}" },
    effectiveDateTime: "#{date}T10:00:00Z",
    valueCodeableConcept: { coding: [ PREGNANT_SNOMED ], text: "Pregnant" }
  }
end

# ---------------------------------------------------------------------------
# Population definition (hand-authored so both consumers compute known counts).
#
# 24 patients, C01..C24. Unless a row says otherwise: beneficiary class 01,
# GPRA community true, alive, and the listed number of ambulatory visits in
# 2025. :established diabetes is a problem-list onset of 2019-06-15.
# :in_window hypertension is a purpose of visit on 2025-06-15.
# A1c, PHQ-9, and pregnancy hang on the 2025-03-10 routine visit.
# ---------------------------------------------------------------------------
def population_spec
  [
    # C01 established DM A1c 11, HTN in window, BP 128/78, screened
    { age: 58, gender: "female", diabetes: :established, hypertension: :in_window,
      visits: 2, hba1c: 11, bp: [ 128, 78 ], phq: true },
    # C02 established DM A1c 7 (good control), screened
    { age: 45, gender: "male", diabetes: :established,
      visits: 2, hba1c: 7, phq: true },
    # C03 established DM, no A1c (demo poor, CRS not poor)
    { age: 62, gender: "female", diabetes: :established,
      visits: 2 },
    # C04 established DM A1c 10, screened
    { age: 50, gender: "male", diabetes: :established,
      visits: 2, hba1c: 10, phq: true },
    # C05 established DM A1c 8 (neither band), HTN in window, BP 146/88
    { age: 71, gender: "female", diabetes: :established, hypertension: :in_window,
      visits: 2, hba1c: 8, bp: [ 146, 88 ] },
    # C06 established DM A1c 6 (good control), screened
    { age: 33, gender: "male", diabetes: :established,
      visits: 2, hba1c: 6, phq: true },
    # C07 established DM A1c 12 and PHQ-9, both on its single visit
    # (demo poor; CRS stays out because that is the only visit)
    { age: 40, gender: "female", diabetes: :established,
      visits: 1, hba1c: 12, phq: true },
    # C08 DM first recorded 2025-04-01, A1c 7 (demo only; onset during period)
    { age: 55, gender: "male", diabetes: :new,
      visits: 2, hba1c: 7 },
    # C09 HTN in window, BP 132/82, screened
    { age: 60, gender: "male", hypertension: :in_window,
      visits: 2, bp: [ 132, 82 ], phq: true },
    # C10 HTN in window, BP 128/92 (diastolic)
    { age: 52, gender: "female", hypertension: :in_window,
      visits: 2, bp: [ 128, 92 ] },
    # C11 HTN in window, BP 118/74, screened
    { age: 46, gender: "female", hypertension: :in_window,
      visits: 2, bp: [ 118, 74 ], phq: true },
    # C12 age-85 edge, HTN in window, no BP
    { age: 85, gender: "male", hypertension: :in_window,
      visits: 2 },
    # C13 HTN on 2023-05-01 (before the CRS year lookback), BP 122/78, screened
    { age: 64, gender: "male", hypertension: :before_window,
      visits: 2, bp: [ 122, 78 ], phq: true },
    # C14 HTN in window plus ESRD, BP 130/80
    { age: 48, gender: "female", hypertension: :in_window, esrd: true,
      visits: 2, bp: [ 130, 80 ] },
    # C15 HTN in window, pregnant during the period, BP 116/70, screened
    { age: 29, gender: "female", hypertension: :in_window, pregnant: true,
      visits: 2, bp: [ 116, 70 ], phq: true },
    # C16 established DM A1c 10, outside the GPRA community, screened
    { age: 42, gender: "female", diabetes: :established, community: false,
      visits: 2, hba1c: 10, phq: true },
    # C17 HTN in window, BP 136/84, beneficiary class 99
    { age: 67, gender: "male", hypertension: :in_window, beneficiary: "99",
      visits: 2, bp: [ 136, 84 ] },
    # C18 adolescent 16, screened
    { age: 16, gender: "female", visits: 1, phq: true },
    # C19 adolescent 14, not screened
    { age: 14, gender: "male", visits: 1 },
    # C20 calendar 12 at period end but CRS age 11 at period start,
    # so outside both depression strata, screened
    { age: 12, gender: "female", visits: 1, phq: true },
    # C21 child 8, under every depression age floor
    { age: 8, gender: "male", visits: 1 },
    # C22 adult, screened
    { age: 29, gender: "female", visits: 1, phq: true },
    # C23 adult, not screened
    { age: 41, gender: "male", visits: 1 },
    # C24 age 86, screened (above both blood-pressure age caps)
    { age: 86, gender: "female", visits: 1, phq: true }
  ]
end

def append_encounter(resources, counters, patient_id, date)
  counters[:enc] += 1
  resources << encounter_resource(patient_id: patient_id, seq: counters[:enc], date: date)
  cerner_id("enc", counters[:enc])
end

def append_pov(resources, counters, patient_id, codings, text, date)
  encounter_id = append_encounter(resources, counters, patient_id, date)
  counters[:cond] += 1
  resources << pov_condition(patient_id: patient_id, seq: counters[:cond],
    encounter_id: encounter_id, codings: codings, text: text, date: date)
end

def build_primary
  resources = []
  counters = { enc: 0, cond: 0, a1c: 0, bp: 0, phq: 0, preg: 0 }

  population_spec.each_with_index do |spec, idx|
    seq = idx + 1
    pid = cerner_id("pt", seq)
    resources << patient_resource(seq: seq, gender: spec[:gender], age: spec[:age],
      beneficiary: spec.fetch(:beneficiary, "01"), community: spec.fetch(:community, true))

    visit_ids = Array.new(spec[:visits]) do |i|
      append_encounter(resources, counters, pid, VISIT_DATES.fetch(i))
    end
    # First routine visit. Every clinical observation below that is not
    # already on a later routine visit (BP) hangs here, so none invents a day.
    anchor_id = visit_ids.fetch(0)
    anchor_date = VISIT_DATES.fetch(0)

    case spec[:diabetes]
    when :established
      counters[:cond] += 1
      resources << problem_list_condition(patient_id: pid, seq: counters[:cond],
        codings: DM_CODINGS, text: DM_ICD10[:display], date: ESTABLISHED_DM_DATE)
    when :new
      append_pov(resources, counters, pid, DM_CODINGS, DM_ICD10[:display], NEW_DM_DATE)
    end

    case spec[:hypertension]
    when :in_window
      append_pov(resources, counters, pid, HTN_CODINGS, HTN_ICD10[:display], HTN_IN_WINDOW_DATE)
    when :before_window
      append_pov(resources, counters, pid, HTN_CODINGS, HTN_ICD10[:display], HTN_BEFORE_WINDOW_DATE)
    end

    if spec[:esrd]
      counters[:cond] += 1
      resources << problem_list_condition(patient_id: pid, seq: counters[:cond],
        codings: [ ESRD_ICD10 ], text: ESRD_ICD10[:display], date: ESRD_DATE)
    end

    if spec[:hba1c]
      counters[:a1c] += 1
      resources << hba1c_resource(patient_id: pid, seq: counters[:a1c], value: spec[:hba1c],
        encounter_id: anchor_id, date: anchor_date)
    end

    if spec[:bp]
      counters[:bp] += 1
      systolic, diastolic = spec[:bp]
      resources << bp_resource(patient_id: pid, seq: counters[:bp], encounter_id: visit_ids.last,
        systolic: systolic, diastolic: diastolic, date: VISIT_DATES.fetch(spec[:visits] - 1))
    end

    if spec[:pregnant]
      counters[:preg] += 1
      resources << pregnancy_resource(patient_id: pid, seq: counters[:preg],
        encounter_id: anchor_id, date: anchor_date)
    end

    if spec[:phq]
      counters[:phq] += 1
      resources << phq9_resource(patient_id: pid, seq: counters[:phq], score: (seq * 3) % 11,
        encounter_id: anchor_id, date: anchor_date)
    end
  end

  resources
end

# Supplemental channel: same normalized UDS-attribute shape as the other
# populations. The code system is SyntheticPopulation::SUPPLEMENTAL_ATTRIBUTE_SYSTEM.
ATTRIBUTE_CS = "https://terminology.lakeraven.com/CodeSystem/uds-supplemental-attribute"
VALUE_CS = "https://terminology.lakeraven.com/CodeSystem/uds-supplemental-value"
PAYER_CS = "https://terminology.lakeraven.com/CodeSystem/uds-payer-category"

SUPPLEMENTAL_PROFILES = [
  # [patient_seq, sliding-fee class, housing, agricultural worker, veteran, payers]
  # C01 is dual-eligible: Medicare and Medicaid at the same time.
  [ 1, "class-a", "housed", "none", "non-veteran", %w[medicaid medicare] ],
  [ 2, "class-b", "housed", "none", "non-veteran", %w[private] ],
  [ 9, "class-c", "housed", "seasonal", "non-veteran", %w[uninsured] ],
  [ 16, "class-d", "doubling-up", "none", "veteran", %w[medicaid] ],
  [ 22, "class-e", "unsheltered", "none", "non-veteran", %w[uninsured] ]
].freeze

def supplemental_observation(patient_seq:, seq:, attribute:, value:)
  {
    resourceType: "Observation",
    id: cerner_id("suppl-obs", seq),
    status: "final",
    category: [ { coding: [ { system: "http://terminology.hl7.org/CodeSystem/observation-category",
                          code: "social-history" } ] } ],
    code: { coding: [ { system: ATTRIBUTE_CS, code: attribute } ], text: attribute },
    subject: { reference: "Patient/#{cerner_id('pt', patient_seq)}" },
    effectiveDateTime: "2025-12-31",
    valueCodeableConcept: { coding: [ { system: VALUE_CS, code: value } ], text: value }
  }
end

def build_supplemental
  obs_seq = 0
  cov_seq = 0
  SUPPLEMENTAL_PROFILES.flat_map do |patient_seq, fee_class, housing, ag_worker, veteran, payers|
    attributes = { "sliding-fee-class" => fee_class, "housing-status" => housing,
                  "agricultural-worker-status" => ag_worker, "veteran-status" => veteran }
    resources = attributes.map do |attribute, value|
      obs_seq += 1
      supplemental_observation(patient_seq: patient_seq, seq: obs_seq, attribute: attribute, value: value)
    end
    payers.each do |payer|
      cov_seq += 1
      resources << {
        resourceType: "Coverage",
        id: cerner_id("suppl-cov", cov_seq),
        status: "active",
        type: { coding: [ { system: PAYER_CS, code: payer } ], text: payer },
        beneficiary: { reference: "Patient/#{cerner_id('pt', patient_seq)}" },
        payor: [ { display: "Synthetic Payer Organization (demo)" } ],
        period: { start: "2025-01-01", end: "2025-12-31" }
      }
    end
    resources
  end
end

def write_ndjson_feed(dir, resources)
  require "fileutils"
  FileUtils.mkdir_p(dir)
  FileUtils.rm_f(Dir[File.join(dir, "*.ndjson")])
  resources.group_by { |r| r[:resourceType] }.each do |type, of_type|
    path = File.join(dir, "#{type}.ndjson")
    File.write(path, of_type.map { |r| JSON.generate(r) }.join("\n") + "\n")
    puts "Wrote #{path} (#{of_type.size} resources)"
  end
end

if __FILE__ == $PROGRAM_NAME
  fixtures = File.expand_path("../lib/rook/demo/fixtures/cerner", __dir__)
  write_ndjson_feed(File.join(fixtures, "primary_fhir"), build_primary)
  write_ndjson_feed(File.join(fixtures, "supplemental"), build_supplemental)
end
