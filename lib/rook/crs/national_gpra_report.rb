# frozen_string_literal: true

require "rook/reporting_period"
require "rook/crs/population"
require "rook/crs/measures"

module Rook
  module Crs
    # The CRS-faithful National GPRA report over an ingest-seam resource set:
    # evaluates the encoded measures (targets CRS 26.0; encoded from the v25
    # evidence; the 26.0 text delta changes no encoded rule — see the dossiers'
    # CRS 26.0 delta; M evidence is still v25.1, superseded), keeps MeasureReport-backed
    # results (the native output every projection — #98 flat file included —
    # reads from), and exposes per-patient population membership, which is what
    # the parity harness (#99) diffs patient-by-patient against real CRS.
    #
    # Membership labels match features/parity/VOCABULARY.md.
    class NationalGpraReport
      MEASURES = {
        "Diabetes: Glycemic Control" => -> { Measures::PoorGlycemicControl.new },
        "Poor Glycemic Control" => -> { Measures::PoorGlycemicControl.new },
        "Good Glycemic Control" => -> { Measures::GoodGlycemicControl.new },
        "Controlling High Blood Pressure" => -> { Measures::ControllingHighBloodPressure.new },
        "Depression Screening 12-17" => -> {
          Measures::DepressionScreening.new(age_range: 12..17, stratum_label: "12-17")
        },
        "Depression Screening 18+" => -> {
          Measures::DepressionScreening.new(age_range: 18.., stratum_label: "18+")
        }
      }.freeze

      # Alias keys name a measure that already has a parity-table label.
      # "Diabetes: Glycemic Control" is the poor-control measure; the label
      # for that result is "Poor Glycemic Control".
      PARITY_LABEL_ALIASES = {
        "Diabetes: Glycemic Control" => "Poor Glycemic Control"
      }.freeze

      def initialize(resources:, period:)
        @population = Population.new(resources)
        @period = ReportingPeriod.wrap(period)
        @measures = MEASURES.transform_values(&:call)
      end

      attr_reader :period

      # False when a patient whose DEMO status could not be read (CRS 26.0
      # §1.2.1) is in a denominator: those patients are counted as before,
      # so the run is not proof that every DEMO patient was left out.
      def complete?
        incomplete_reasons.empty?
      end

      # Patients whose PatientRecord#demo_status is :unreadable and who are
      # in at least one denominator of the measures this report runs, those
      # denominators taken with them included (they are counted as before).
      # An unreadable patient in no denominator changes no count.
      def demo_status_unreadable_count
        @demo_status_unreadable_count ||= begin
          counted = denominator_patient_ids
          demo_statuses.count { |patient, status| status == :unreadable && counted.include?(patient.id) }
        end
      end

      def incomplete_reasons
        count = demo_status_unreadable_count
        return [] if count.zero?

        noun = count == 1 ? "patient" : "patients"
        [ "DEMO status unreadable for #{count} #{noun} in a denominator (CRS §1.2.1): " \
          "they are counted as before; " \
          "each needs a current, usable name and exactly one rpms-demo-patient flag" ]
      end

      # One MeasureReport-backed result per distinct measure.
      def results
        @results ||= @measures.values.uniq(&:id).map do |measure|
          measure.evaluate(denominator_base, @period)
        end
      end

      # Parity-table label for a result: the MEASURES key, by measure id.
      # Alias keys collapse onto the canonical label. Titles are not consulted.
      def parity_label(result)
        parity_labels_by_measure_id.fetch(result.measure.id) do
          raise ArgumentError, "no parity label for measure #{result.measure.id.inspect}"
        end
      end

      # Per-patient records the evaluation runs over (PatientRecord objects,
      # in resource order). Read-only access for callers that derive further
      # facts from the same resource set.
      def patient_records
        @population.patients
      end

      # Population membership of every canonical parity label, computed once:
      # { label => { denominator: [patient ids], numerator: [patient ids] } }.
      # Alias labels are not repeated; they collapse onto their canonical label.
      def memberships
        @memberships ||= (MEASURES.keys - PARITY_LABEL_ALIASES.keys).to_h do |label|
          [ label, { denominator: membership(label, :denominator), numerator: membership(label, :numerator) } ]
        end
      end

      def in_denominator?(patient_id, label)
        membership(label, :denominator).include?(patient_id.to_s)
      end

      def in_numerator?(patient_id, label)
        membership(label, :numerator).include?(patient_id.to_s)
      end

      # CRS patient lists (§2.1.2.7). Trio scope: the no-documented-A1c list;
      # the remaining lists arrive with their measures. PatientRecord objects,
      # derived once — on_patient_list? reads this list.
      def patient_list(name)
        case name
        when "diabetic patients without a documented A1c"
          measure = @measures.fetch("Poor Glycemic Control")
          measure.denominator(denominator_base, @period)
                 .reject { |patient| patient.a1c_documented?(@period) }
        else
          raise ArgumentError, "unknown patient list: #{name.inspect}"
        end
      end

      def on_patient_list?(patient_id, list)
        patient_list(list).any? { |patient| patient.id == patient_id.to_s }
      end

      private

      # DEMO status of each patient (PatientRecord#demo_status), with name
      # periods read as of the end of the report period, never today, so a
      # run gives the same answer on any day.
      def demo_statuses
        @demo_statuses ||= @population.patients.map { |patient| [ patient, patient.demo_status(@period.end) ] }
      end

      # Every measure, membership query and patient list runs over this:
      # the population with DEMO patients removed (CRS 26.0 §1.2.1,
      # docs/measures/populations.md). :unreadable patients stay in.
      def denominator_base
        @denominator_base ||= demo_statuses.reject { |_patient, status| status == :demo }.map(&:first)
      end

      # Ids of every patient in the denominator of any measure this report
      # runs, over denominator_base.
      def denominator_patient_ids
        @measures.values.uniq(&:id).each_with_object(Set.new) do |measure, ids|
          measure.denominator(denominator_base, @period).each { |patient| ids << patient.id }
        end
      end

      def parity_labels_by_measure_id
        @parity_labels_by_measure_id ||= MEASURES.each_key.with_object({}) do |key, labels|
          canonical = PARITY_LABEL_ALIASES.fetch(key, key)
          labels[@measures.fetch(canonical).id] = canonical
        end
      end

      def membership(label, population_kind)
        measure = @measures.fetch(label) do
          raise ArgumentError, "unknown membership label: #{label.inspect} " \
                               "(see features/parity/VOCABULARY.md)"
        end
        patients =
          case population_kind
          when :denominator then measure.denominator(denominator_base, @period)
          when :numerator then measure.numerator(denominator_base, @period)
          end
        patients.map(&:id)
      end
    end
  end
end
