# frozen_string_literal: true

# Offline golden-master recorder fakes and five-measure CRS fixtures shared by
# parity tests. Not a Minitest class, so requiring it does not register extra cases.

require_relative "../../features/parity/support/crs_report"
require_relative "../../features/parity/support/golden_master_recorder"
require_relative "../../features/parity/support/parity_population"
require_relative "../../features/parity/support/seed_renderer"

module GoldenMasterRecorderSharedHarness
  RECORDER = ParityHarness::GoldenMasterRecorder
  REPORT = ParityHarness::CrsReport
  POP = ParityHarness::ParityPopulation
  RENDERER = ParityHarness::SeedRenderer
  SEEDABLE_PATH = File.expand_path("fixtures/seedable_population.yml", __dir__).freeze
  TWIN_IMAGE = "registry.example.test/rook/openrpms:pin"
  BGP_BUILD = "IHS CLINICAL REPORTING 26.0"

  class ClosableTwin
    attr_reader :close_count

    def initialize
      @close_count = 0
    end

    def close
      @close_count += 1
    end
  end

  class FakeReport
    def initialize(hrns:, run_result:)
      @hrns = hrns
      @run_result = run_result
    end

    def hrn(dfn)
      @hrns.fetch(dfn)
    end

    def run(period:)
      @run_result
    end
  end

  class ReplaySeeder
    attr_reader :calls, :dfn_hrns

    def initialize(dfn_by_parity)
      @dfn_by_parity = dfn_by_parity.transform_keys(&:to_s)
      @calls = []
      @dfn_hrns = {}
      @visit_ien = 70_000
      @parity_by_id = RENDERER.new(POP.load(SEEDABLE_PATH)).render.each_with_object({}) do |call, acc|
        next unless call.fetch(:method) == :seed_patient

        acc[call.dig(:args, :id)] = call.fetch(:ref)
      end
    end

    def seed_patient(**args)
      @calls << [ :seed_patient, args ]
      parity_id = @parity_by_id.fetch(args.fetch(:id))
      dfn = @dfn_by_parity.fetch(parity_id)
      @dfn_hrns[dfn] = format("%06d", dfn)
      dfn
    end

    def seed_visit(**args)
      @calls << [ :seed_visit, args ]
      @visit_ien += 1
    end
  end

  class FiveMeasureFixture
    def initialize(population)
      @population = population
    end

    def five_measure_success_report
      hrn_rp801 = default_hrns.fetch(11_801)
      hrn_rp802 = default_hrns.fetch(11_802)
      hrn_rp804 = default_hrns.fetch(11_804)
      shared_glycemic_denom = default_dfn_map.values.map { |dfn| default_hrns.fetch(dfn) }
      report = {
        "Diabetes: Glycemic Control" => {
          "numerator" => { "Poor Glycemic Control (GPRA)" => [ hrn_rp801 ] },
          "denominator" => shared_glycemic_denom,
          "exclusion" => {}
        },
        "Good Glycemic Control" => {
          "numerator" => { "Good Glycemic Control" => [ hrn_rp802 ] },
          "denominator" => shared_glycemic_denom,
          "exclusion" => {}
        },
        "Controlling High Blood Pressure - Million Hearts" => {
          "numerator" => { "Controlled BP (GPRA)" => [ hrn_rp802 ] },
          "denominator" => [ hrn_rp802, hrn_rp804 ],
          "exclusion" => {}
        },
        "Depression Screening" => {
          "numerator" => { "Documented Depression Screening (18+ UP) (GPRA)" => [] },
          "denominator" => [ hrn_rp801 ],
          "exclusion" => {}
        },
        "Depression Screening 12-17" => {
          "numerator" => { "Documented Depression Screening (12-17 UP) (GPRA)" => [ hrn_rp804 ] },
          "denominator" => [ hrn_rp804 ],
          "exclusion" => {}
        },
        "Access to Dental Service" => {
          "numerator" => { "Documented Dental Visit (GPRA)" => [ hrn_rp802 ] },
          "denominator" => [ hrn_rp801, hrn_rp802 ],
          "exclusion" => {}
        },
        "Dental Sealants" => {
          "numerator" => { "With intact dental sealants (GPRA)" => [] },
          "denominator" => [ hrn_rp804 ],
          "exclusion" => {}
        },
        "Topical Fluoride" => {
          "numerator" => { "With topical fluoride application (GPRA)" => [] },
          "denominator" => [ hrn_rp804 ],
          "exclusion" => {}
        },
        "Influenza 6 months-17" => {
          "numerator" => { "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" => [] },
          "denominator" => [ hrn_rp801 ],
          "exclusion" => {}
        },
        "Influenza" => {
          "numerator" => { "Documented Influenza IZ 18+ (GPRAMA)" => [] },
          "denominator" => [ hrn_rp801 ],
          "exclusion" => {}
        }
      }
      attach_patients!(report)
      report
    end

    def attach_patients!(report)
      name_by_hrn = default_name_by_hrn
      report.each do |name, entry|
        code = case name
        when "Depression Screening", "Depression Screening 12-17", "Access to Dental Service", "Dental Sealants",
          "Topical Fluoride", "Influenza 6 months-17", "Influenza" then "UP"
        when "Controlling High Blood Pressure - Million Hearts" then "HTN PT"
        else "UPDM"
        end
        hrns = []
        hrns.concat(Array(entry.fetch("denominator")).map(&:to_s))
        entry.fetch("numerator").each_value { |values| hrns.concat(Array(values).map(&:to_s)) }
        entry.fetch("exclusion").each_value { |values| hrns.concat(Array(values).map(&:to_s)) }
        entry["patients"] = hrns.uniq.to_h do |hrn|
          printed = name_by_hrn.fetch(hrn)
          in_denom = Array(entry.fetch("denominator")).map(&:to_s).include?(hrn)
          [ hrn, { "name" => printed, "denominators" => in_denom ? [ code ] : [] } ]
        end
      end
    end

    private

    def default_dfn_map
      {
        "RP801" => 11_801,
        "RP802" => 11_802,
        "RP803" => 11_803,
        "RP804" => 11_804
      }
    end

    def default_hrns
      default_dfn_map.values.to_h { |dfn| [ dfn, format("%06d", dfn) ] }
    end

    def printed_name_for_parity(parity_id)
      patient = @population.patients.find { |entry| entry.parity_id == parity_id }
      raise "missing parity id #{parity_id}" unless patient

      patient.name[0, 23].strip
    end

    def default_name_by_hrn
      default_dfn_map.to_h do |parity_id, dfn|
        [ default_hrns.fetch(dfn), printed_name_for_parity(parity_id) ]
      end
    end
  end
end
