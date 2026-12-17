# frozen_string_literal: true

require "fileutils"
require "json"
require "rook/ingest"
require "rook/crs"
require_relative "parity_population"

module ParityHarness
  # Renders one population to FHIR NDJSON. RPMS keeps beneficiary, GPRA residency,
  # and clinic on the primary resources; every other platform emits those as
  # supplemental Observations. Ids come from the platform and the parity id.
  # The platform directory also records the population content hash so a
  # later comparison can reject a rendering of a different population.
  class PopulationRenderer
    PLATFORMS = %w[rpms epic greenway ecw nextgen cerner].freeze
    DEFAULT_ROOT = File.expand_path("../population", __dir__).freeze
    PARITY_ID_SYSTEM = "urn:lakeraven:rook:parity-id"
    POPULATION_HASH_NAME = "population_hash"
    SUPPLEMENTAL_FACT_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-supplemental-fact"
    BENEFICIARY_SYSTEM = "https://terminology.lakeraven.com/CodeSystem/ihs-beneficiary-class"
    SUPPLEMENTAL_FACTS = PLATFORMS.to_h { |platform|
      [ platform, (platform == "rpms" ? [] : %w[beneficiary-class gpra-community clinic-code]).freeze ]
    }.freeze
    T = Rook::Crs::Terminology
    ACT = { "A" => "AMB", "H" => "IMP" }.freeze
    GENDER = { "F" => "female", "M" => "male" }.freeze
    ACT_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
    OBS_CATEGORY = "http://terminology.hl7.org/CodeSystem/observation-category"
    COND_CATEGORY = "http://terminology.hl7.org/CodeSystem/condition-category"
    CLINICAL_STATUS = "http://terminology.hl7.org/CodeSystem/condition-clinical"
    DATA_ABSENT = "http://terminology.hl7.org/CodeSystem/data-absent-reason"
    UCUM = "http://unitsofmeasure.org"

    def initialize(population) = @population = population

    def render(platform, root: DEFAULT_ROOT)
      platform = platform.to_s
      raise ArgumentError, "unknown platform #{platform.inspect}" unless PLATFORMS.include?(platform)

      facts = SUPPLEMENTAL_FACTS.fetch(platform)
      primary_dir = File.join(root, platform, "primary_fhir")
      supplemental_dir = File.join(root, platform, "supplemental")
      # Only this renderer's NDJSON, so a re-render leaves no stale resource type.
      [ primary_dir, supplemental_dir ].each { |dir|
        Dir.glob(File.join(dir, "*.ndjson")).each { |path| File.delete(path) }
      }
      write_bucket(primary_dir, primary_resources(platform))
      feeds = [ feed(primary_dir, platform, :primary_fhir) ]
      unless facts.empty?
        write_bucket(supplemental_dir, { "Observation" => supplemental_observations(platform, facts) })
        feeds << feed(supplemental_dir, platform, :supplemental)
      end
      write_population_hash(root, platform)
      feeds
    end

    # Feeds for a rendering already on disk at +root+/+platform+.
    # +primary_fhir+ is required; +supplemental+ is included when that
    # directory is present. Source ids and channels match #feed.
    def feeds_for(platform, root:)
      platform = platform.to_s
      raise ArgumentError, "unknown platform #{platform.inspect}" unless PLATFORMS.include?(platform)

      primary_dir = File.join(root, platform, "primary_fhir")
      feeds = [ feed(primary_dir, platform, :primary_fhir) ]
      supplemental_dir = File.join(root, platform, "supplemental")
      feeds << feed(supplemental_dir, platform, :supplemental) if File.directory?(supplemental_dir)
      feeds
    end

    private

    def primary_resources(platform)
      buckets = { "Patient" => [], "Encounter" => [], "Condition" => [], "Observation" => [], "Procedure" => [],
                  "Immunization" => [], "AllergyIntolerance" => [] }
      @population.patients.each do |patient|
        buckets["Patient"] << patient_resource(platform, patient)
        numbered(patient.visits).each { |visit, n|
          buckets["Encounter"] << encounter_resource(platform, patient, visit, n)
        }
        numbered(patient.povs).each { |pov, n| buckets["Condition"] << pov_resource(platform, patient, pov, n) }
        numbered(patient.problems).each { |problem, n|
          buckets["Condition"] << problem_resource(platform, patient, problem, n)
        }
        numbered(patient.labs).each { |lab, n| buckets["Observation"] << lab_resource(platform, patient, lab, n) }
        numbered(patient.vitals).each { |vital, n|
          buckets["Observation"] << vital_resource(platform, patient, vital, n)
        }
        numbered(patient.dentals).each { |dental, n|
          buckets["Procedure"] << dental_resource(platform, patient, dental, n)
        }
        numbered(patient.exams).each { |exam, n| buckets["Observation"] << exam_resource(platform, patient, exam, n) }
        numbered(patient.immunizations).each { |row, n|
          buckets["Immunization"] << immunization_resource(platform, patient, row, n)
        }
        numbered(patient.refusals).each { |row, n|
          buckets["Immunization"] << refusal_resource(platform, patient, row, n)
        }
        numbered(patient.contraindications).each { |row, n|
          buckets["AllergyIntolerance"] << contraindication_resource(platform, patient, row, n)
        }
      end
      buckets
    end

    def patient_resource(platform, patient)
      resource = document("Patient", patient_id(platform, patient),
        "identifier" => [ { "system" => PARITY_ID_SYSTEM, "value" => patient.parity_id } ],
        "name" => [ { "family" => "ZZROOKPARITY", "given" => [ patient.name.split(",", 2).last.to_s ] } ],
        "gender" => GENDER[patient.sex], "birthDate" => iso_date(patient.dob))
      resource["deceasedDateTime"] = iso_date(patient.deceased) if patient.deceased
      return resource unless platform == "rpms"

      resource["extension"] = [
        { "url" => T::IHS_BENEFICIARY_EXT, "valueCode" => patient.beneficiary },
        { "url" => T::GPRA_COMMUNITY_EXT, "valueBoolean" => gpra_resident?(patient) }
      ]
      resource
    end

    def encounter_resource(platform, patient, visit, n)
      resource = document("Encounter", resource_id(platform, patient, "encounter", n),
        "status" => "finished", "class" => coding(ACT_SYSTEM, ACT[visit["service_category"]]),
        "subject" => subject(platform, patient), "period" => { "start" => iso_date(visit["date"]) })
      resource["type"] = [ codeable(T::CLINIC_CODE_SYSTEM, visit["clinic"].to_s) ] if platform == "rpms"
      resource
    end

    def pov_resource(platform, patient, pov, n)
      encounter_id, visit_date = encounter_for(platform, patient, pov["visit"])
      document("Condition", resource_id(platform, patient, "pov", n),
        "category" => [ codeable(COND_CATEGORY, "encounter-diagnosis") ],
        "code" => diagnosis_code(pov), "subject" => subject(platform, patient),
        "encounter" => ref("Encounter", encounter_id), "recordedDate" => visit_date)
    end

    def problem_resource(platform, patient, problem, n)
      resource = document("Condition", resource_id(platform, patient, "problem", n),
        "clinicalStatus" => codeable(CLINICAL_STATUS, problem["status"].to_s),
        "category" => [ codeable(COND_CATEGORY, "problem-list-item") ],
        "code" => diagnosis_code(problem), "subject" => subject(platform, patient),
        "recordedDate" => iso_date(problem["entered"]))
      resource["onsetDateTime"] = iso_date(problem["onset"]) if problem["onset"]
      resource
    end

    def lab_resource(platform, patient, lab, n)
      resulted = lab["resulted"]
      resource = observation(platform, patient, "lab", n, "laboratory", T::LOINC, lab["loinc"].to_s)
      resource["effectiveDateTime"] = resulted
      if lab["value"].nil?
        # No value and no issued: a test without a result (fhir-mapping.md).
        resource["dataAbsentReason"] = codeable(DATA_ABSENT, "unknown")
      else
        resource["issued"] = resulted
        resource["valueQuantity"] = quantity(lab["value"], lab["unit"], lab["unit"])
      end
      resource
    end

    def vital_resource(platform, patient, vital, n)
      encounter_id, visit_date = encounter_for(platform, patient, vital["visit"])
      linked = { "effectiveDateTime" => visit_date, "encounter" => ref("Encounter", encounter_id) }
      if vital["type"] == "BP"
        observation(platform, patient, "bp", n, "vital-signs", T::LOINC, "85354-9").merge(linked).merge(
          "component" => [
            { "code" => codeable(T::LOINC, "8480-6"), "valueQuantity" => quantity(vital["systolic"], "mmHg", "mm[Hg]") },
            { "code" => codeable(T::LOINC, "8462-4"), "valueQuantity" => quantity(vital["diastolic"], "mmHg", "mm[Hg]") }
          ])
      else
        observation(platform, patient, "phq9", n, "survey", T::LOINC, T::PHQ9_LOINC).merge(linked).merge(
          "valueQuantity" => quantity(vital["score"], "{score}", "{score}"))
      end
    end

    # A V DENTAL row: a completed Procedure on its visit's date.
    def dental_resource(platform, patient, dental, n)
      encounter_id, visit_date = encounter_for(platform, patient, dental["visit"])
      document("Procedure", resource_id(platform, patient, "dental", n),
        "status" => "completed", "code" => codeable(T::RPMS_DENTAL_SYSTEM, dental["code"].to_s),
        "subject" => subject(platform, patient), "encounter" => ref("Encounter", encounter_id),
        "performedDateTime" => visit_date)
    end

    # A V EXAM row: a final Observation on its visit's date.
    def exam_resource(platform, patient, exam, n)
      encounter_id, visit_date = encounter_for(platform, patient, exam["visit"])
      observation(platform, patient, "exam", n, "exam", T::PCC_EXAM_SYSTEM, exam["code"].to_s).merge(
        "encounter" => ref("Encounter", encounter_id), "effectiveDateTime" => visit_date)
    end

    # A V IMMUNIZATION row: a completed Immunization on its visit's date.
    def immunization_resource(platform, patient, row, n)
      encounter_id, visit_date = encounter_for(platform, patient, row["visit"])
      document("Immunization", resource_id(platform, patient, "immunization", n),
        "status" => "completed", "vaccineCode" => codeable(T::CVX, row["cvx"].to_s),
        "patient" => subject(platform, patient), "encounter" => ref("Encounter", encounter_id),
        "occurrenceDateTime" => visit_date)
    end

    # A PCC refusal (NMI): a not-done Immunization with the PCC reason, no visit.
    def refusal_resource(platform, patient, row, n)
      document("Immunization", resource_id(platform, patient, "refusal", n),
        "status" => "not-done", "vaccineCode" => codeable(T::CVX, row["cvx"].to_s),
        "statusReason" => codeable(T::PCC_REFUSAL_REASON_SYSTEM, row["reason"].to_s),
        "patient" => subject(platform, patient), "occurrenceDateTime" => iso_date(row["date"]))
    end

    # A BI patient contraindication: a confirmed, active AllergyIntolerance to the vaccine.
    def contraindication_resource(platform, patient, row, n)
      document("AllergyIntolerance", resource_id(platform, patient, "contraindication", n),
        "clinicalStatus" => codeable(T::ALLERGY_CLINICAL_SYSTEM, "active"),
        "verificationStatus" => codeable(T::ALLERGY_VERIFICATION_SYSTEM, "confirmed"),
        "code" => codeable(T::CVX, row["cvx"].to_s),
        "reaction" => [ { "manifestation" => [ codeable(T::IMMUNIZATION_CONTRAINDICATION_SYSTEM, row["reason"].to_s) ] } ],
        "patient" => subject(platform, patient), "recordedDate" => iso_date(row["date"]))
    end

    def supplemental_observations(platform, facts)
      @population.patients.flat_map do |patient|
        out = []
        if facts.include?("beneficiary-class")
          out << fact(platform, patient, "beneficiary-class", 1,
            "valueCodeableConcept" => codeable(BENEFICIARY_SYSTEM, patient.beneficiary))
        end
        if facts.include?("gpra-community")
          out << fact(platform, patient, "gpra-community", 1, "valueBoolean" => gpra_resident?(patient))
        end
        next out unless facts.include?("clinic-code")

        out + numbered(patient.visits).map { |visit, n|
          fact(platform, patient, "clinic-code", n,
            "encounter" => ref("Encounter", resource_id(platform, patient, "encounter", n)),
            "valueCodeableConcept" => codeable(T::CLINIC_CODE_SYSTEM, visit["clinic"].to_s))
        }
      end
    end

    def observation(platform, patient, kind, n, category, system, code)
      document("Observation", resource_id(platform, patient, kind, n),
        "status" => "final", "category" => [ codeable(OBS_CATEGORY, category) ],
        "code" => codeable(system, code), "subject" => subject(platform, patient))
    end

    def fact(platform, patient, code, n, extra)
      observation(platform, patient, code, n, "social-history", SUPPLEMENTAL_FACT_SYSTEM, code).merge(extra)
    end

    def encounter_for(platform, patient, visit_key)
      index = patient.visits.index { |visit| visit["key"] == visit_key }
      [ resource_id(platform, patient, "encounter", index + 1), iso_date(patient.visits[index]["date"]) ]
    end

    def numbered(list) = Array(list).each_with_index.map { |row, index| [ row, index + 1 ] }

    def gpra_resident?(patient) = @population.gpra_communities.include?(patient.community)

    def patient_id(platform, patient) = "#{platform}-#{patient.parity_id.downcase}"

    def resource_id(platform, patient, kind, n) = "#{patient_id(platform, patient)}-#{kind}-#{n}"

    def subject(platform, patient) = ref("Patient", patient_id(platform, patient))

    def ref(type, id) = { "reference" => "#{type}/#{id}" }

    # ICD-10, then SNOMED CT when the row carries snomed_ct.
    def diagnosis_code(row)
      codings = [ coding(T::ICD10, row["code"].to_s) ]
      snomed = row["snomed_ct"]
      codings << coding(T::SNOMED, snomed) if snomed.is_a?(String)
      { "coding" => codings }
    end

    def coding(system, code) = { "system" => system, "code" => code }

    def codeable(system, code) = { "coding" => [ coding(system, code) ] }

    def quantity(value, unit, code) = { "value" => value, "unit" => unit, "system" => UCUM, "code" => code }

    def iso_date(value) = value.is_a?(Date) ? value.iso8601 : value.to_s

    def document(type, id, fields) = { "resourceType" => type, "id" => id }.merge(fields)

    def write_population_hash(root, platform)
      File.write(File.join(root, platform, POPULATION_HASH_NAME), "#{@population.content_hash}\n")
    end

    def write_bucket(dir, buckets)
      FileUtils.mkdir_p(dir)
      buckets.each do |type, resources|
        next if resources.empty?

        File.write(File.join(dir, "#{type}.ndjson"),
          "#{resources.map { |resource| JSON.generate(resource) }.join("\n")}\n")
      end
    end

    def feed(dir, platform, channel)
      suffix = channel == :supplemental ? "supplemental" : "fhir"
      Rook::Ingest::NdjsonFeed.directory(dir, source: Rook::SourceDescriptor.new(
        id: "parity-#{platform}-#{suffix}", platform: platform, channel: channel
      ))
    end
  end
end
