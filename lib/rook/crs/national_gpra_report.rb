# frozen_string_literal: true

require "rook/reporting_period"
require "rook/site_profile"
require "rook/source_coverage"
require "rook/measure_result"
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
    # Built from +resources:+, or from +site_profile:+ (a
    # Rook::SiteProfile::Application, whose resources are evaluated and whose
    # version and undetermined rows the report then carries); exactly one.
    # A patient with an Encounter the site profile could not determine
    # (cancelled and entered-in-error Encounters aside) is held out of every
    # denominator, numerator, membership, patient list and result count, on
    # either path: neither in nor out. #patient_records still holds every
    # patient. An undetermined Encounter whose subject is not a Patient in the
    # set (a reference resolves to the last non-empty +/+ segment, after one
    # trailing +/_history/<vid>+ is removed) is
    # counted in #unattributed_undetermined_encounters; while that is above
    # zero no patient is in or out of anything and every patient is held out.
    # The profile's version must be a non-empty String with no edge whitespace,
    # no control (an interior tab, newline or carriage return aside), format,
    # default-ignorable or blank-filler character, and at least one visible
    # character (ArgumentError otherwise).
    #
    # Membership labels match features/parity/VOCABULARY.md.
    #
    # The CRS 26.0 dental measures (§2.2; rook#121) are computed through
    # DENTAL_MEASURES, #dental_results and #undetermined_dental_records, and
    # answer #in_denominator? / #in_numerator?. MEASURES, #results,
    # #memberships, the renderers and the golden master stay the trio: dental
    # joins the report output once it has twin parity (rook#150). The CRS 26.0
    # influenza measures (§2.3.1; rook#256) are kept apart the same way:
    # INFLUENZA_MEASURES, #influenza_results, #undetermined_influenza_records
    # and #unclassified_immunizations, answering #in_denominator? /
    # #in_numerator?. Its four patient lists (§2.3.1.7; rook#275) are
    # INFLUENZA_PATIENT_LISTS, read through #patient_list / #on_patient_list?,
    # with the patients Rook cannot place in #influenza_undetermined_list;
    # they come from the same measure objects and denominator base the rates
    # use, and stay out of #results, #memberships, the renderers and the golden
    # master. #influenza_undetermined_age_patients lists the
    # User Population patients with no usable birth date (in no influenza
    # denominator, so on no list).
    #
    # An optional +coverage:+ (a Rook::SourceCoverage, rook#158) says which
    # loaded source supplies each data element. A measure whose
    # #required_elements include one no loaded source supplies could not be
    # determined for the whole site: its entry in #results, #dental_results
    # or #influenza_results is a MeasureResult.could_not_determine naming the
    # uncovered elements, #memberships maps its label to
    # { could_not_determine: [...] }, its membership queries and patient lists
    # raise MeasureResult::NotDeterminedError, and #incomplete_reasons gives
    # one line per such measure. The site-wide readers of an undetermined
    # measure raise too: #unresolved_bp_readings for Controlling High Blood
    # Pressure; #influenza_undetermined_age_patients,
    # #undetermined_influenza_records and #unclassified_immunizations when any
    # influenza measure is; #undetermined_dental_records when any dental
    # measure is. Covered measures evaluate as without
    # coverage; with +coverage: nil+ nothing changes.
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

      # CRS 26.0 dental GPRA measures (§2.2.1-2.2.3). Kept apart from MEASURES
      # until twin parity (rook#150): not in #results, #memberships or the
      # golden master.
      DENTAL_MEASURES = {
        "Dental Access" => -> { Measures::DentalAccess.new },
        "Dental Sealants" => -> { Measures::DentalSealants.new },
        "Topical Fluoride" => -> { Measures::TopicalFluoride.new }
      }.freeze

      # CRS 26.0 influenza measures (§2.3.1; GPRA denominators 3 and 4, and denominator 5).
      # Kept apart from MEASURES until twin parity, like DENTAL_MEASURES.
      INFLUENZA_MEASURES = {
        "Influenza 6 months-17" => -> { Measures::InfluenzaImmunization.new(stratum: :pediatric) },
        "Influenza 18+" => -> { Measures::InfluenzaImmunization.new(stratum: :adult) },
        "Influenza 65+" => -> { Measures::InfluenzaImmunization.new(stratum: :elderly) }
      }.freeze

      # CRS 26.0 §2.3.1.7 influenza patient lists, in CRS order, each mapped to
      # its INFLUENZA_MEASURES label and side of the numerator.
      INFLUENZA_PATIENT_LIST_SPECS = {
        "influenza 6 months-17 with vaccination, contraindication or NMI refusal" =>
          [ "Influenza 6 months-17", :with ],
        "influenza 6 months-17 without vaccination, contraindication or NMI refusal" =>
          [ "Influenza 6 months-17", :without ],
        "influenza 18+ with vaccination, contraindication or NMI refusal" =>
          [ "Influenza 18+", :with ],
        "influenza 18+ without vaccination, contraindication or NMI refusal" =>
          [ "Influenza 18+", :without ]
      }.freeze
      INFLUENZA_PATIENT_LISTS = INFLUENZA_PATIENT_LIST_SPECS.keys.freeze
      # The INFLUENZA_MEASURES labels §2.3.1.7 gives lists to. Denominator 5
      # (65+) has none: its patients are on the 18+ lists.
      INFLUENZA_LIST_STRATA = INFLUENZA_PATIENT_LIST_SPECS.values.map(&:first).uniq.freeze
      private_constant :INFLUENZA_PATIENT_LIST_SPECS, :INFLUENZA_LIST_STRATA

      # Alias keys name a measure that already has a parity-table label.
      # "Diabetes: Glycemic Control" is the poor-control measure; the label
      # for that result is "Poor Glycemic Control".
      PARITY_LABEL_ALIASES = {
        "Diabetes: Glycemic Control" => "Poor Glycemic Control"
      }.freeze

      # Never allowed in a version: format, private use, surrogate, unassigned,
      # separators, default-ignorable characters, blank fillers, and controls
      # other than tab, newline and carriage return.
      HIDDEN_VERSION_CHAR = /[\p{Cf}\p{Co}\p{Cs}\p{Cn}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}\u115F\u1160\u3164\uFFA0\u2800\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]/
      VISIBLE_VERSION_CHAR = /(?![\p{M}])[[:graph:]]/
      private_constant :HIDDEN_VERSION_CHAR, :VISIBLE_VERSION_CHAR

      def initialize(period:, resources: nil, site_profile: nil, coverage: nil)
        if resources.nil? == site_profile.nil?
          raise ArgumentError, "give exactly one of resources: or site_profile:"
        end
        unless site_profile.nil? || site_profile.is_a?(Rook::SiteProfile::Application)
          raise ArgumentError, "site_profile: must be a Rook::SiteProfile::Application, " \
                               "got #{site_profile.class}"
        end
        unless coverage.nil? || coverage.is_a?(Rook::SourceCoverage)
          raise ArgumentError, "coverage: must be a Rook::SourceCoverage, got #{coverage.class}"
        end

        validate_version!(site_profile) if site_profile
        @site_profile = site_profile
        @coverage = coverage
        @population = Population.new(site_profile ? site_profile.resources : resources)
        @period = ReportingPeriod.wrap(period)
        @measures = MEASURES.transform_values(&:call)
        @dental_measures = DENTAL_MEASURES.transform_values(&:call)
        @influenza_measures = INFLUENZA_MEASURES.transform_values(&:call)
      end

      attr_reader :period, :coverage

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
        demo_status_reasons + unconfirmed_extracted_reasons + coverage_reasons
      end

      # One reason per distinct measure no loaded source can feed, in
      # MEASURES (aliases collapsed), DENTAL_MEASURES, INFLUENZA_MEASURES order.
      def coverage_reasons
        labelled_measures.filter_map do |label, measure|
          missing = missing_elements(measure)
          not_determined_text(label, missing) unless missing.empty?
        end
      end

      # Extracted evidence nobody confirmed: excluded from every measure and
      # listed as "could not determine" (rook#202).
      def excluded_unconfirmed
        @population.excluded_unconfirmed
      end

      # Extracted evidence a person confirmed, counted like primary evidence.
      def confirmed_extracted
        @population.confirmed_extracted
      end

      # The extractor's own Provenance: lineage, not evidence.
      def extraction_lineage
        @population.extraction_lineage
      end

      # Resources held out because they belong to an unconfirmed extracted Patient.
      def held_out_with_unconfirmed_patients
        @population.held_out_with_unconfirmed_patients
      end

      def unconfirmed_extracted_reasons
        count = excluded_unconfirmed.size
        return [] if count.zero?

        noun = count == 1 ? "resource" : "resources"
        held = held_out_with_unconfirmed_patients
        held_text = held.zero? ? "" : "; #{held} further #{held == 1 ? 'resource belongs' : 'resources belong'} " \
                                       "to an unconfirmed patient and #{held == 1 ? 'is' : 'are'} held out"
        [ "could not determine #{count} #{noun} extracted from a document: " \
          "excluded from every measure until a person confirms #{count == 1 ? 'it' : 'them'}#{held_text}" ]
      end

      def demo_status_reasons
        count = demo_status_unreadable_count
        return [] if count.zero?

        noun = count == 1 ? "patient" : "patients"
        [ "DEMO status unreadable for #{count} #{noun} in a denominator (CRS §1.2.1): " \
          "they are counted as before; " \
          "each needs a current, usable name and exactly one rpms-demo-patient flag" ]
      end

      # The site profile version the resources were mapped under, or nil
      # when the report was not built through a profile.
      def site_profile_version
        @site_profile&.version
      end

      # The profile's undetermined Encounter rows, or [] without a profile.
      def undetermined_encounters
        @site_profile ? @site_profile.undetermined : []
      end

      # Ids (Strings, resource order) of the patients held out of every
      # measure for an undetermined Encounter.
      # While #unattributed_undetermined_encounters is above zero, that is
      # every patient.
      def undetermined_patients
        @undetermined_patients ||=
          if unattributed_undetermined_encounters.positive?
            @population.patients.map(&:id)
          else
            @population.patients.select(&:undetermined?).map(&:id)
          end
      end

      # Counted Encounters carrying the undetermined marker whose subject
      # resolves to no patient in the set. They cannot be attributed, so the
      # report fails closed: no patient is in or out of any measure.
      def unattributed_undetermined_encounters
        @population.unattributed_undetermined_encounters
      end

      # One MeasureReport-backed result per distinct measure.
      def results
        @results ||= @measures.values.uniq(&:id).map { |measure| evaluate(measure) }
      end

      # One MeasureResult per dental measure, in DENTAL_MEASURES label order.
      def dental_results
        @dental_results ||= @dental_measures.values.map { |measure| evaluate(measure) }
      end

      # Dental records, across every patient record in the set (held-out
      # patients included), that a dental measure would read but that carry no
      # date. They never satisfy a numerator. Raises NotDeterminedError while
      # any dental measure is undetermined.
      def undetermined_dental_records
        @dental_measures.each_value { |measure| ensure_determined!(measure) }
        @population.patients.sum(&:undetermined_dental_record_count)
      end

      # One MeasureResult per influenza measure, in INFLUENZA_MEASURES order.
      def influenza_results
        @influenza_results ||= @influenza_measures.values.map { |measure| evaluate(measure) }
      end

      # Ids (Strings, resource order) of determined User Population patients
      # whose birthDate is missing or not a parseable FHIR date: in no
      # influenza denominator, "cannot determine age". This and the next two
      # readers raise NotDeterminedError while any influenza measure is
      # undetermined.
      def influenza_undetermined_age_patients
        ensure_influenza_determined!
        determined_patients.select { |p| p.user_population?(@period) && !p.birth_date_known? }.map { |p| p.id.to_s }
      end

      # Otherwise-qualifying influenza records, across every patient record in
      # the set (held-out patients included), with no parseable date. They
      # never satisfy a numerator.
      def undetermined_influenza_records
        ensure_influenza_determined!
        @population.patients.sum(&:undetermined_influenza_record_count)
      end

      # Immunizations (not entered-in-error), across every patient, with no
      # CVX coding carrying a String code: Rook cannot tell whether they are
      # influenza, so they never count.
      def unclassified_immunizations
        ensure_influenza_determined!
        @population.patients.sum(&:unclassified_immunization_count)
      end

      # Parity-table label for a result: the MEASURES key, by measure id.
      # Alias keys collapse onto the canonical label. Titles are not consulted.
      def parity_label(result)
        parity_labels_by_measure_id.fetch(result.measure.id) do
          raise ArgumentError, "no parity label for measure #{result.measure.id.inspect}"
        end
      end

      # Per-patient records of EVERY patient, held-out ones included (the
      # measures run over the determined ones only), as PatientRecord
      # objects in resource order. Read-only access for callers that derive
      # further facts from the same resource set.
      def patient_records
        @population.patients
      end

      # Population membership of every canonical parity label, computed once:
      # { label => { denominator: [patient ids], numerator: [patient ids] } }, or
      # { label => { could_not_determine: [missing element ids] } } for a
      # measure no loaded source can feed.
      # Alias labels are not repeated; they collapse onto their canonical label.
      def memberships
        @memberships ||= (MEASURES.keys - PARITY_LABEL_ALIASES.keys).to_h do |label|
          missing = missing_elements(@measures.fetch(label))
          next [ label, { could_not_determine: missing } ] unless missing.empty?

          [ label, { denominator: membership(label, :denominator), numerator: membership(label, :numerator) } ]
        end
      end

      def in_denominator?(patient_id, label)
        membership(label, :denominator).include?(patient_id.to_s)
      end

      def in_numerator?(patient_id, label)
        membership(label, :numerator).include?(patient_id.to_s)
      end

      # In-period BP readings with no resolvable encounter (rook#251), summed
      # over the determined patients in the Controlling High Blood Pressure
      # denominator. They never count, and fail the numerator closed when
      # dated after the last resolved reading. Raises NotDeterminedError while
      # that measure is undetermined.
      def unresolved_bp_readings
        measure = @measures.fetch("Controlling High Blood Pressure")
        ensure_determined!(measure)
        measure.denominator(denominator_base, @period).sum { |p| p.unresolved_bp_readings(@period) }
      end

      # CRS patient lists (§2.1.2.7; influenza §2.3.1.7). The no-documented-A1c
      # list and INFLUENZA_PATIENT_LISTS; the remaining lists arrive with their
      # measures. PatientRecord objects in resource order — on_patient_list?
      # reads this list. An influenza "without" list leaves out the patients
      # in #influenza_undetermined_list.
      def patient_list(name)
        if name == "diabetic patients without a documented A1c"
          measure = @measures.fetch("Poor Glycemic Control")
          ensure_determined!(measure)
          measure.denominator(denominator_base, @period)
                 .reject { |patient| patient.a1c_documented?(@period) }
        elsif INFLUENZA_PATIENT_LIST_SPECS.key?(name)
          label, side = INFLUENZA_PATIENT_LIST_SPECS.fetch(name)
          influenza_partition(label).fetch(side)
        else
          raise ArgumentError, "unknown patient list: #{name.inspect}"
        end
      end

      # The patients of an influenza stratum's denominator outside its
      # numerator whose answer Rook cannot determine, as CareGap entries with
      # the measure's gap reason, in resource order. They are on neither the
      # "with" nor the "without" list. +label+ is an INFLUENZA_MEASURES key
      # with §2.3.1.7 lists ("Influenza 6 months-17" or "Influenza 18+");
      # "Influenza 65+" has no list, so it raises like an unknown label.
      def influenza_undetermined_list(label)
        unless INFLUENZA_LIST_STRATA.include?(label)
          raise ArgumentError, "unknown influenza patient-list stratum: #{label.inspect}"
        end

        measure = @influenza_measures.fetch(label)
        influenza_partition(label).fetch(:undetermined).map do |patient|
          Rook::MeasureResult::CareGap.new(patient: patient, reason: measure.gap_reason(patient, @period))
        end
      end

      def on_patient_list?(patient_id, list)
        patient_list(list).any? { |patient| patient.id == patient_id.to_s }
      end

      private

      # The elements +measure+ requires that no loaded source supplies, in
      # Rook::SourceCoverage::ELEMENTS order; [] without coverage.
      def missing_elements(measure)
        return [] if @coverage.nil?

        @coverage.uncovered(measure.required_elements)
      end

      def evaluate(measure)
        missing = missing_elements(measure)
        return measure.evaluate(denominator_base, @period) if missing.empty?

        Rook::MeasureResult.could_not_determine(measure: measure, period: @period, missing_elements: missing)
      end

      # A measure no loaded source can feed has no patient in or out of it.
      def ensure_determined!(measure)
        missing = missing_elements(measure)
        return if missing.empty?

        raise Rook::MeasureResult::NotDeterminedError, not_determined_text(measure.title, missing)
      end

      def ensure_influenza_determined!
        @influenza_measures.each_value { |measure| ensure_determined!(measure) }
      end

      def not_determined_text(name, missing)
        "could not determine #{name}: no loaded source supplies " \
          "#{missing.map { |element| Rook::SourceCoverage::ELEMENTS.fetch(element) }.join(', ')}"
      end

      # { label => measure } for each distinct measure this report runs, in
      # MEASURES (aliases collapsed), DENTAL_MEASURES, INFLUENZA_MEASURES order.
      def labelled_measures
        @labelled_measures ||= @measures.except(*PARITY_LABEL_ALIASES.keys)
                                        .merge(@dental_measures, @influenza_measures)
      end

      # { with:, without:, undetermined: } PatientRecords of one influenza
      # stratum, in resource order, from the same measure and denominator base
      # the rate uses. One predicate splits them, so the lists cannot drift:
      # without + undetermined = denominator - numerator.
      def influenza_partition(label)
        @influenza_partitions ||= {}
        @influenza_partitions[label] ||= begin
          measure = @influenza_measures.fetch(label)
          ensure_determined!(measure)
          with = measure.numerator(denominator_base, @period)
          in_with = with.to_set.compare_by_identity
          others = measure.denominator(denominator_base, @period).reject { |patient| in_with.include?(patient) }
          undetermined, without = others.partition { |patient| patient.undetermined_influenza_evidence?(@period) }
          { with: with.freeze, without: without.freeze, undetermined: undetermined.freeze }.freeze
        end
      end

      # DEMO status of each patient (PatientRecord#demo_status), with name
      # periods read as of the end of the report period, never today, so a
      # run gives the same answer on any day.
      def demo_statuses
        @demo_statuses ||= @population.patients.map { |patient| [ patient, patient.demo_status(@period.end) ] }
      end

      # Every measure, membership query and patient list runs over this:
      # the determined patients with DEMO patients removed (CRS 26.0 §1.2.1,
      # docs/measures/populations.md). :unreadable patients stay in.
      def denominator_base
        @denominator_base ||= begin
          demo = Set.new.compare_by_identity
          demo_statuses.each { |patient, status| demo << patient if status == :demo }
          determined_patients.reject { |patient| demo.include?(patient) }
        end
      end

      # Ids of every patient in the denominator of any measure this report
      # runs and can determine, over denominator_base.
      def denominator_patient_ids
        determined = labelled_measures.values.select { |measure| missing_elements(measure).empty? }
        determined.each_with_object(Set.new) do |measure, ids|
          measure.denominator(denominator_base, @period).each { |patient| ids << patient.id }
        end
      end

      # A report must not claim a version a reader cannot see or trust: a
      # non-empty String, no edge whitespace, no format, private-use,
      # unassigned, surrogate, line or paragraph separator character. An
      # interior control character is allowed because the spec
      # (report_renderer_site_profile_test) pins that the renderer turns it
      # into a space.
      def validate_version!(site_profile)
        version = site_profile.version
        valid = version.is_a?(String) && version.valid_encoding? && !version.empty? &&
                !version.match?(/\A[[:space:]]|[[:space:]]\z/) &&
                !version.match?(HIDDEN_VERSION_CHAR) && version.match?(VISIBLE_VERSION_CHAR)
        return if valid

        raise ArgumentError, "site_profile version must be a non-empty String with no edge whitespace " \
                             "or invisible characters"
      end

      def determined_patients
        @determined_patients ||=
          unattributed_undetermined_encounters.positive? ? [] : @population.patients.reject(&:undetermined?)
      end

      def parity_labels_by_measure_id
        @parity_labels_by_measure_id ||= MEASURES.each_key.with_object({}) do |key, labels|
          canonical = PARITY_LABEL_ALIASES.fetch(key, key)
          labels[@measures.fetch(canonical).id] = canonical
        end
      end

      def membership(label, population_kind)
        measure = @measures.fetch(label) do
          @dental_measures.fetch(label) do
            @influenza_measures.fetch(label) do
              raise ArgumentError, "unknown membership label: #{label.inspect} " \
                                   "(see features/parity/VOCABULARY.md)"
            end
          end
        end
        ensure_determined!(measure)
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
