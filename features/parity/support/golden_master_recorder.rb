# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "community_taxonomy_setup"
require_relative "crs_report"
require_relative "crs_twin"
require_relative "fileman_seeder"
require_relative "lab_taxonomy_setup"
require_relative "parity_population"
require_relative "parity_table"
require_relative "seed_renderer"
require "rpms_rpc/api/ddr_fileman"

module ParityHarness
  # CRS golden master written from the twin (rook#205).
  # Before rename, the temp file is loaded through ParityTable.load_golden_master,
  # and a file the reader rejects is removed instead of installed.
  # ParityTable.load_crs_golden_master reads this file. Keys, in order:
  # source, bgp_build, twin_image, population_hash, period, measures.
  # source is the string "crs". bgp_build is the BGP package label, read
  # once as soon as the twin is open and before site setup, seeding or the
  # report. The stored label is the stripped label. It is accepted only
  # when it is entirely printable ASCII (0x20..0x7E) and
  # "<package name> <version>", where the version is the text after the
  # last ASCII space, the package name before it is non-blank, and the
  # version is CRS_VERSION ("26.0"). A blank label, a label that names no
  # version, or any other version raises. twin_image is the image the
  # recording ran against.
  # population_hash is the loaded population's content_hash. The
  # sha256 of the population file's bytes is only the guard that those
  # bytes did not change during the run; it is not written. period is the
  # inclusive start and end as ISO-8601 dates. measures maps each
  # ParityTable::MEASURES label that has a seeded denominator to
  # denominator, numerator and exclusion, each a sorted unique list of
  # parity ids, in ParityTable::MEASURES order. MEASURE_LABELS pairs a
  # CRS measure name and a numerator list name with that label.
  # Numerator ids are that one list. Exclusion ids are every id on the
  # CRS measure's exclusion lists, so an empty
  # exclusion list is what CrsReport declares when a measure has none
  # (CRS's own exclusions show only as absence from the denominator). A
  # mapped measure whose denominator is empty is left out of measures.
  # omitted_measures is those labels, sorted, after the last successful
  # record. Recording raises when every mapped measure would be left out.
  # REQUIRED_MEASURES (the two influenza labels, rook#257) are never left
  # out: a mapped required label whose CRS measure is absent from the report
  # result, or whose denominator is empty after read-back, raises one Error
  # naming every such label, before any file is written.
  # new takes measure_labels (default MEASURE_LABELS), stores a
  # deep-frozen copy, and checks that copy with assert_measure_labels!.
  # Each key array is duplicated with its strings duplicated and frozen,
  # each label string is duplicated and frozen, and the hash is frozen.
  # The hash must be a subset of MEASURE_LABELS
  # (each key present there with the same label); anything else raises
  # Error naming the offending label. The recorder uses the copy wherever
  # it used MEASURE_LABELS. unmapped_measures is the
  # ParityTable::MEASURES labels the hash does not map, in that order.
  # incomplete_measures is every ParityTable::MEASURES label before record
  # and after a failed record, and after a successful record the unmapped
  # labels plus omitted_measures, in ParityTable::MEASURES order.
  # complete? is true only after a successful record that wrote every
  # ParityTable::MEASURES label. record resets that state when it starts
  # and sets the recorded flag and omitted_measures only after the twin
  # has closed, so a close that raises leaves the recording incomplete.
  # Report health record numbers become those parity ids; an HRN that is
  # not a seeded patient is dropped. Read-back runs on each CRS measure
  # before that mapping. Per measure, a patients row is read back only
  # when its name and HRN agree. An HRN that maps to a seeded parity id
  # must print that patient's CRS name (the population name truncated to
  # 23 characters and stripped). A row that prints a seeded patient's CRS
  # name under an HRN the recorder did not map for that patient cannot be
  # read back. Every HRN listed in the measure's denominator, numerator
  # lists or exclusion lists must have a patients row in that measure.
  # Every numerator HRN and every exclusion HRN must be in that measure's
  # denominator. No HRN, DFN or patient name is written.
  class GoldenMasterRecorder
    class Error < StandardError; end

    PREFIX = "could not determine CRS membership"
    NO_TWIN = "#{PREFIX}: no twin configured".freeze
    # Same text as ParityTable::CRS_VERSION. The BGP label's version must match.
    CRS_VERSION = ParityTable::CRS_VERSION
    # Same directory and file name as ParityTable.crs_golden_path.
    DEFAULT_DIR = ParityTable::GOLDEN_DIR
    # Width of the CRS patient-list name column (CrsReport patient line).
    CRS_NAME_WIDTH = 23
    # CRS measure name and numerator list name, mapped to the label written
    # for that list. A label outside ParityTable::MEASURES is a programming
    # error, refused when this file loads.
    MEASURE_LABELS = {
      [ "Diabetes: Glycemic Control", "Poor Glycemic Control (GPRA)" ] =>
        "Poor Glycemic Control",
      [ "Good Glycemic Control", "Good Glycemic Control" ] =>
        "Good Glycemic Control",
      [ "Controlling High Blood Pressure - Million Hearts", "Controlled BP (GPRA)" ] =>
        "Controlling High Blood Pressure",
      [ "Depression Screening 12-17", "Documented Depression Screening (12-17 UP) (GPRA)" ] =>
        "Depression Screening 12-17",
      [ "Depression Screening", "Documented Depression Screening (18+ UP) (GPRA)" ] =>
        "Depression Screening 18+",
      [ "Access to Dental Service", "Documented Dental Visit (GPRA)" ] =>
        "Dental Access",
      [ "Dental Sealants", "With intact dental sealants (GPRA)" ] =>
        "Dental Sealants",
      [ "Topical Fluoride", "With topical fluoride application (GPRA)" ] =>
        "Topical Fluoride",
      [ "Influenza 6 months-17", "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" ] =>
        "Influenza 6 months-17",
      [ "Influenza", "Documented Influenza IZ 18+ (GPRAMA)" ] =>
        "Influenza 18+"
    }.freeze
    # Labels a recording must carry (rook#257). When the CRS result lacks the
    # measure, or its denominator is empty after read-back, record raises
    # before anything is written. Never recorded as 0/0, never omitted.
    REQUIRED_MEASURES = [ "Influenza 6 months-17", "Influenza 18+" ].freeze
    private_constant :CRS_NAME_WIDTH

    def self.assert_measure_labels!(labels)
      labels.each do |(crs_name, list_name), label|
        next if MEASURE_LABELS[[ crs_name, list_name ]] == label

        raise Error, "#{PREFIX}: #{label} is not the measure label for #{crs_name} list #{list_name}"
      end

      seen = {}
      labels.each do |(crs_name, list_name), label|
        raise Error, "#{PREFIX}: #{label} is mapped more than once" if seen[label]

        seen[label] = true
        unless ParityTable::MEASURES.include?(label)
          raise Error, "#{PREFIX}: #{label} is not a parity measure"
        end

        measure = CrsReport::MEASURES.find { |item| item.name == crs_name }
        raise Error, "#{PREFIX}: #{crs_name} is not a CRS measure" unless measure

        declared = measure.lists.fetch(:numerator).values
        next if declared.include?(list_name)

        raise Error, "#{PREFIX}: #{crs_name} list #{list_name} is not a numerator list"
      end
    end
    assert_measure_labels!(MEASURE_LABELS)
    REQUIRED_MEASURES.each do |label|
      next if ParityTable::MEASURES.include?(label) && MEASURE_LABELS.value?(label)

      raise Error, "#{PREFIX}: required measure #{label} is not a mapped parity measure"
    end

    # File name is the literal stem "crs-v26-" plus the inclusive bounds,
    # never a name derived from the period year. The stem is
    # ParityTable::CRS_GOLDEN_STEM, and the file name is
    # ParityTable.crs_golden_filename, the same name crs_golden_path uses.
    # dir defaults to ParityTable's golden directory. The directory argument
    # stays so a recording can be written somewhere else.
    def self.path_for(period, dir: DEFAULT_DIR)
      File.join(dir, ParityTable.crs_golden_filename(period))
    end

    # Byte digest of the population file. The written population_hash is
    # ParityPopulation#content_hash; this digest only detects a file that
    # changes during record.
    def self.population_hash(path)
      "sha256:#{Digest::SHA256.file(path).hexdigest}"
    end

    attr_reader :omitted_measures

    def initialize(population_path:, out_dir:, twin_image:, twin_source: nil,
      site_setup: nil, seeder_for: nil, report_for: nil, bgp_build_for: nil,
      measure_labels: MEASURE_LABELS)
      @measure_labels = frozen_measure_labels(measure_labels)
      self.class.assert_measure_labels!(@measure_labels)
      reset_recording!
      @population_path = population_path
      @out_dir = out_dir
      @twin_image = twin_image
      # The default source is the only one that consults the environment.
      # An injected source is already a twin, or a decision to open one.
      @check_env = twin_source.nil?
      @twin_source = twin_source || -> { CrsTwin.from_env }
      @site_setup = site_setup || ->(twin) { install_site(twin) }
      @seeder_for = seeder_for || ->(twin) { FilemanSeeder.new(twin) }
      @report_for = report_for || ->(twin) { CrsReport.new(twin) }
      @bgp_build_for = bgp_build_for || ->(twin) { read_bgp_build(twin) }
    end

    def unmapped_measures
      mapped = @measure_labels.values
      ParityTable::MEASURES.reject { |label| mapped.include?(label) }
    end

    # Before a successful record, and after a failed one, every parity
    # label is incomplete. Afterwards, unmapped labels and labels left out
    # for an empty denominator, in ParityTable::MEASURES order.
    def incomplete_measures
      return ParityTable::MEASURES unless @recorded

      missing = unmapped_measures + @omitted_measures
      ParityTable::MEASURES.select { |label| missing.include?(label) }
    end

    def complete?
      @recorded && incomplete_measures.empty?
    end

    def record
      # A failed record, or one not finished, is not complete. Reset before
      # any check so a previous success cannot linger.
      reset_recording!
      # missing_variables opens no socket. Printed names are refused right
      # after render, and sign-on waits until then, so a bad population
      # never touches the twin.
      check_twin_env! if @check_env
      image = required_twin_image
      # Byte digest of the population file. Taken before render or the twin,
      # and checked again immediately before the rename. The written
      # population_hash is the loaded population's content_hash.
      population_sha = self.class.population_hash(@population_path)
      population = ParityPopulation.load(@population_path)
      calls = SeedRenderer.new(population).render
      seeded = seeded_parity_ids(calls)
      printed = printed_names(population, seeded)
      refuse_shared_printed_names!(printed)
      raise Error, "#{PREFIX}: no seed_patient call" if seeded.empty?

      twin = @twin_source.call
      begin
        path, omitted = write_master(twin, population, calls, image, population_sha, printed)
      ensure
        twin.close
      end
      # A close that raises never reaches here, so the recording stays incomplete.
      @omitted_measures = omitted
      @recorded = true
      path
    rescue Error
      raise
    rescue StandardError => error
      # Seeders, site setup and the brokers raise their own errors. One
      # error type is what the rake task aborts on, and the original text
      # stays so the failure still names the patient, measure or RPC.
      raise Error, "#{PREFIX}: #{error.message}", cause: error
    end

    private

    # Caller's hash, key arrays, and strings stay mutable. The copy is what
    # assert_measure_labels! checks and what later reads use.
    def frozen_measure_labels(labels)
      labels.to_h do |key, label|
        [ key.map { |text| text.dup.freeze }.freeze, label.dup.freeze ]
      end.freeze
    end

    def reset_recording!
      @omitted_measures = []
      @recorded = false
    end

    def check_twin_env!
      missing = CrsTwin.missing_variables
      return if missing.empty?
      raise Error, NO_TWIN if missing == CrsTwin::LIVE_VARIABLES

      raise Error, "#{NO_TWIN}: #{missing.join(", ")}"
    end

    def required_twin_image
      image = @twin_image.to_s.strip
      raise Error, "#{PREFIX}: set ROOK_CRS_TWIN_IMAGE to the twin image" if image.empty?

      image
    end

    def install_site(twin)
      # The report runs against the division's community taxonomy. The A1c
      # lab taxonomy is filed after it, the same order as the site-file harness.
      CommunityTaxonomySetup.new(twin).run
      LabTaxonomySetup.new(twin).run
    end

    def write_master(twin, population, calls, image, population_sha, printed)
      bgp = accepted_bgp_build(twin)
      @site_setup.call(twin)
      seeder = @seeder_for.call(twin)
      planted = replay(seeder, calls)
      report = @report_for.call(twin)
      hrn_to_parity, hrns_by_parity = health_record_numbers(report, planted)
      result = report.run(period: population.period)
      absent = absent_required(result)
      crs_measures = read_measures(result, hrn_to_parity, hrns_by_parity, printed, skip: absent.values)
      require_any_seeded_denominator!(crs_measures)
      require_required_rows!(crs_measures, absent)
      measures, omitted = parity_measures(crs_measures)
      require_population_unchanged!(population_sha)
      body = "#{JSON.pretty_generate(document(population, image, bgp, measures))}\n"
      path = self.class.path_for(population.period, dir: @out_dir)
      atomic_write(path, body, population)
      [ path, omitted ]
    end

    # Sorted parity ids of every seed_patient call. An empty render is not a
    # recording: nothing seeded cannot be checked against a denominator.
    def seeded_parity_ids(calls)
      calls.filter_map { |call|
        next unless call.fetch(:method) == :seed_patient

        call.fetch(:parity_id)
      }.uniq.sort
    end

    # { ref: } is the value an earlier call returned (a DFN or a visit IEN).
    # Anything else is passed through, including hashes that merely contain
    # other arguments.
    def replay(seeder, calls)
      refs = {}
      planted = []
      calls.each do |call|
        args = resolve_refs(call.fetch(:args), refs)
        result = seeder.public_send(call.fetch(:method), **args)
        require_dfn!(call, result)
        refs[call.fetch(:ref)] = result
        next unless call.fetch(:method) == :seed_patient

        planted << [ call.fetch(:parity_id), result ]
      end
      planted
    end

    def resolve_refs(value, refs)
      case value
      when Hash
        return resolved_ref(value, refs) if value.keys == [ :ref ]

        value.to_h { |key, child| [ key, resolve_refs(child, refs) ] }
      when Array
        value.map { |child| resolve_refs(child, refs) }
      else
        value
      end
    end

    def resolved_ref(value, refs)
      ref = value.fetch(:ref)
      raise Error, "#{PREFIX}: unknown ref #{ref}" unless refs.key?(ref)

      refs.fetch(ref)
    end

    # A chart lookup needs the DFN seed_patient returned. Anything that is
    # not a positive integer is not a DFN.
    def require_dfn!(call, result)
      return unless call.fetch(:method) == :seed_patient
      return if result.is_a?(Integer) && result.positive?

      raise Error, "#{PREFIX}: #{call.fetch(:parity_id)} has no DFN"
    end

    def health_record_numbers(report, planted)
      by_hrn = {}
      by_parity = {}
      planted.each do |parity_id, dfn|
        text = read_hrn(report, parity_id, dfn)
        raise Error, "#{PREFIX}: #{parity_id} has no health record number" if text.empty?

        (by_hrn[text] ||= []) << parity_id
        list = (by_parity[parity_id] ||= [])
        list << text unless list.include?(text)
      end
      refuse_shared_hrns!(by_hrn)
      [ by_hrn.transform_values(&:first), by_parity ]
    end

    # A failure from the report names the parity id whose chart was looked up.
    def read_hrn(report, parity_id, dfn)
      report.hrn(dfn).to_s.strip
    rescue Error
      raise
    rescue StandardError => error
      raise Error, "#{PREFIX}: #{parity_id}: #{error.message}", cause: error
    end

    def refuse_shared_hrns!(by_hrn)
      shared = by_hrn.select { |_hrn, ids| ids.uniq.size > 1 }
      return if shared.empty?

      detail = shared.map { |_hrn, ids| ids.uniq.join(" and ") }.join("; ")
      raise Error, "#{PREFIX}: #{detail} share a health record number"
    end

    # { label => CRS measure name } for each mapped required label whose CRS
    # measure is not in the report result at all.
    def absent_required(result)
      return {} unless result.is_a?(Hash)

      @measure_labels.each_with_object({}) do |((crs_name, _list_name), label), absent|
        absent[label] = crs_name if REQUIRED_MEASURES.include?(label) && !result.key?(crs_name)
      end
    end

    # Nothing seeded in any mapped CRS denominator is the more basic failure,
    # so it is named before a required label is.
    def require_any_seeded_denominator!(crs_measures)
      present = @measure_labels.filter_map do |(crs_name, _list_name), label|
        [ label, crs_measures.fetch(crs_name) ] if crs_measures.key?(crs_name)
      end.to_h
      return if present.empty?

      require_seeded_denominator!(present)
    end

    # A required label whose CRS measure is absent, or whose denominator is
    # empty after read-back, fails the recording before any file is written.
    # One Error names every such label in ParityTable::MEASURES order.
    def require_required_rows!(crs_measures, absent)
      empty = @measure_labels.filter_map do |(crs_name, _list_name), label|
        next unless REQUIRED_MEASURES.include?(label) && !absent.key?(label)

        label if crs_measures.fetch(crs_name).fetch("denominator").empty?
      end
      missing = ParityTable::MEASURES.select { |label| absent.key?(label) || empty.include?(label) }
      return if missing.empty?

      raise Error, "#{PREFIX}: the CRS output has no rows for #{missing.join(", ")}"
    end

    def read_measures(result, hrn_to_parity, hrns_by_parity, printed_by_parity, skip: [])
      raise Error, "#{PREFIX}: CRS report returned no measure results" unless result.is_a?(Hash)

      CrsReport::MEASURES.reject { |measure| skip.include?(measure.name) }.to_h do |measure|
        name = measure.name
        entry = read_measure(measure, result[name], hrn_to_parity, hrns_by_parity, printed_by_parity)
        [ name, entry ]
      end
    end

    def read_measure(measure, entry, hrn_to_parity, hrns_by_parity, printed_by_parity)
      name = measure.name
      raise Error, "#{PREFIX}: #{name} could not be read back" unless entry.is_a?(Hash)

      numerator = entry["numerator"]
      denominator = entry["denominator"]
      exclusion = entry["exclusion"]
      raise Error, "#{PREFIX}: #{name} numerator could not be read back" unless numerator.is_a?(Hash)
      raise Error, "#{PREFIX}: #{name} denominator could not be read back" unless denominator.is_a?(Array)
      raise Error, "#{PREFIX}: #{name} exclusion could not be read back" unless exclusion.is_a?(Hash)

      patients = require_patients(name, entry["patients"])
      verify_printed_names!(name, patients, hrn_to_parity, hrns_by_parity, printed_by_parity)
      require_listed_patient_rows!(name, denominator, numerator, exclusion, patients)
      require_members_in_denominator!(name, numerator, exclusion, denominator)
      {
        "numerator" => translate_role(measure, :numerator, numerator, hrn_to_parity),
        "denominator" => translate_ids(denominator, hrn_to_parity),
        "exclusion" => translate_role(measure, :exclusion, exclusion, hrn_to_parity)
      }
    end

    def require_patients(measure_name, patients)
      unless patients.is_a?(Hash) && patients.each_value.all? { |row| patient_row?(row) }
        raise Error, "#{PREFIX}: #{measure_name} patients could not be read back"
      end

      patients
    end

    def patient_row?(row)
      row.is_a?(Hash) && row["name"].is_a?(String) && row["denominators"].is_a?(Array)
    end

    # Two-way, per measure. A row whose HRN maps to a seeded parity id must
    # print that patient's CRS name. A row that prints a seeded patient's CRS
    # name must use an HRN mapped for that patient.
    def verify_printed_names!(measure, patients, hrn_to_parity, hrns_by_parity, printed_by_parity)
      patients.each do |hrn, row|
        text = hrn.to_s.strip
        printed_name = row["name"].strip
        parity_id = hrn_to_parity[text]
        verify_mapped_printed_name!(measure, parity_id, printed_name, printed_by_parity) if parity_id
        verify_printed_name_hrn!(measure, text, printed_name, hrns_by_parity, printed_by_parity)
      end
    end

    def verify_mapped_printed_name!(measure, parity_id, printed_name, printed_by_parity)
      return if printed_by_parity[parity_id] == printed_name

      raise Error, "#{PREFIX}: #{measure} #{parity_id} CRS name does not match"
    end

    def verify_printed_name_hrn!(measure, hrn, printed_name, hrns_by_parity, printed_by_parity)
      printed_by_parity.each do |parity_id, printed|
        next unless printed_name == printed
        next if hrns_for(hrns_by_parity, parity_id).include?(hrn)

        raise Error, "#{PREFIX}: #{measure} #{parity_id} HRN does not match"
      end
    end

    # Every HRN on the denominator, a numerator list or an exclusion list
    # has to come back as a patients row. Membership in the denominator is
    # required of every numerator and exclusion HRN.
    def require_listed_patient_rows!(measure_name, denominator, numerator, exclusion, patients)
      listed = listed_hrns(denominator, numerator, exclusion)
      present = patients.each_key.map { |hrn| hrn.to_s.strip }
      return if (listed - present).empty?

      raise Error, "#{PREFIX}: #{measure_name} has a listed HRN with no patients row"
    end

    def require_members_in_denominator!(measure_name, numerator, exclusion, denominator)
      covered = member_hrns(denominator)
      outside = lists_outside_denominator(numerator, covered)
      outside += lists_outside_denominator(exclusion, covered)
      return if outside.empty?

      raise Error, "#{PREFIX}: #{measure_name} list #{outside.join(", ")} is not in the denominator"
    end

    def listed_hrns(denominator, numerator, exclusion)
      member_hrns(denominator) + hrns_in_lists(numerator) + hrns_in_lists(exclusion)
    end

    def hrns_in_lists(lists)
      lists.each_value.flat_map { |hrns| hrns.is_a?(Array) ? member_hrns(hrns) : [] }
    end

    def lists_outside_denominator(lists, covered)
      lists.filter_map { |list_name, hrns|
        next unless hrns.is_a?(Array)
        next if member_hrns(hrns).all? { |hrn| covered.include?(hrn) }

        list_name
      }
    end

    def member_hrns(hrns)
      hrns.map { |hrn| hrn.to_s.strip }
    end

    def hrns_for(hrns_by_parity, parity_id)
      hrns = hrns_by_parity[parity_id]
      raise Error, "#{PREFIX}: #{parity_id} has no health record number" if hrns.nil? || hrns.empty?

      hrns
    end

    def printed_names(population, seeded)
      by_id = population.patients.to_h { |patient| [ patient.parity_id, patient.name ] }
      seeded.to_h do |parity_id|
        name = by_id[parity_id]
        raise Error, "#{PREFIX}: #{parity_id} is not in the population" if name.nil?

        printed = crs_printed_name(name)
        raise Error, "#{PREFIX}: #{parity_id} has no CRS name" if printed.empty?

        [ parity_id, printed ]
      end
    end

    def crs_printed_name(name)
      name.to_s[0, CRS_NAME_WIDTH].strip
    end

    # The same printed CRS name on two seeded patients cannot be read back
    # to one parity id. Ids in the message are sorted.
    def refuse_shared_printed_names!(printed_by_parity)
      by_name = {}
      printed_by_parity.each do |parity_id, printed|
        (by_name[printed] ||= []) << parity_id
      end
      shared = by_name.values.select { |ids| ids.uniq.size > 1 }
      return if shared.empty?

      detail = shared.map { |ids| ids.uniq.sort.join(" and ") }.sort.join("; ")
      raise Error, "#{PREFIX}: #{detail} share a printed name"
    end

    # Read-back has already turned CRS health record numbers into parity ids.
    # A mapped row with an empty denominator is left out. None remaining
    # means no seeded patient is in a denominator this file records.
    def parity_measures(crs_measures)
      rows = @measure_labels.to_h do |(crs_name, list_name), label|
        [ label, parity_row(crs_measures, crs_name, list_name) ]
      end
      require_seeded_denominator!(rows)
      omitted = rows.select { |_label, row| row.fetch("denominator").empty? }.keys.sort
      kept = rows.reject { |_label, row| row.fetch("denominator").empty? }
      [ ordered_measures(kept), omitted ]
    end

    # Injected hash order is not the written order.
    def ordered_measures(kept)
      ParityTable::MEASURES.each_with_object({}) do |label, ordered|
        ordered[label] = kept.fetch(label) if kept.key?(label)
      end
    end

    def parity_row(crs_measures, crs_name, list_name)
      entry = crs_measures[crs_name]
      raise Error, "#{PREFIX}: #{crs_name} could not be read back" unless entry.is_a?(Hash)

      {
        "denominator" => sorted_ids(entry.fetch("denominator")),
        "numerator" => sorted_ids(numerator_ids(entry, crs_name, list_name)),
        "exclusion" => exclusion_ids(entry.fetch("exclusion"))
      }
    end

    def numerator_ids(entry, crs_name, list_name)
      lists = entry.fetch("numerator")
      unless lists.is_a?(Hash) && lists.key?(list_name)
        raise Error, "#{PREFIX}: #{crs_name} list #{list_name} could not be read back"
      end

      lists.fetch(list_name)
    end

    def exclusion_ids(lists)
      sorted_ids(lists.each_value.flat_map { |ids| ids })
    end

    def sorted_ids(ids)
      ids.uniq.sort
    end

    def require_seeded_denominator!(measures)
      return if measures.any? { |_label, entry| entry.fetch("denominator").any? }

      raise Error, "#{PREFIX}: no seeded patient is in any denominator"
    end

    def translate_role(measure, role, lists, hrn_to_parity)
      expected = measure.lists.fetch(role).values
      require_role_keys!(measure, expected, lists)
      expected.to_h do |list_name|
        hrns = lists.fetch(list_name)
        [ list_name, translate_member_list(measure.name, list_name, hrns, hrn_to_parity) ]
      end
    end

    def require_role_keys!(measure, expected, lists)
      missing = expected - lists.keys
      extra = lists.keys - expected
      return if missing.empty? && extra.empty?

      raise Error, "#{PREFIX}: #{measure.name} list #{(missing + extra).join(", ")} could not be read back"
    end

    def translate_member_list(measure_name, list_name, hrns, hrn_to_parity)
      unless hrns.is_a?(Array)
        raise Error, "#{PREFIX}: #{measure_name} list #{list_name} could not be read back"
      end

      translate_ids(hrns, hrn_to_parity)
    end

    # CRS counts every chart on the twin. An HRN we did not seed has no
    # parity id and is left out; the ids that remain are sorted and unique.
    def translate_ids(hrns, hrn_to_parity)
      hrns.filter_map { |hrn| hrn_to_parity[hrn.to_s.strip] }.uniq.sort
    end

    # Read once. A refused label raises here, before site setup, seeding or
    # the report. The string returned is the stripped label written as bgp_build.
    def accepted_bgp_build(twin)
      label, version = ParityTable.crs_bgp_label(@bgp_build_for.call(twin))
      raise Error, "#{PREFIX}: bgp_build is blank" if label.empty?
      raise Error, "#{PREFIX}: bgp_build names no CRS version" if version.nil?
      return label if version == CRS_VERSION

      raise Error, "#{PREFIX}: twin runs CRS #{version}, harness targets #{CRS_VERSION}"
    end

    # The string is the PACKAGE row this twin is running. A constant would
    # name the wrong CRS once the image moves.
    def read_bgp_build(twin)
      twin.as_operator do
        rows = RpmsRpc::DdrFileman.list_all(file: "9.4", fields: "@;.01;1;13", part: "BGP", xref: "C")
        bgp_label(rows)
      end
    end

    def bgp_label(rows)
      raise Error, "#{PREFIX}: PACKAGE file 9.4 returned no reply" unless rows.is_a?(Array)

      chosen = rows.select { |row| bgp_package?(row) }
      unless chosen.size == 1
        raise Error, "#{PREFIX}: PACKAGE file 9.4 has #{chosen.size} BGP packages with a name and version"
      end

      name, version = bgp_name_and_version(chosen.first)
      "#{name} #{version}"
    end

    def bgp_package?(row)
      pieces = row[:pieces] if row.is_a?(Hash)
      return false unless pieces.is_a?(Array)

      name, prefix, version = pieces
      prefix.to_s.strip == "BGP" && piece_present?(name) && piece_present?(version)
    end

    def bgp_name_and_version(row)
      name, _prefix, version = row.fetch(:pieces)
      [ name.to_s.strip, version.to_s.strip ]
    end

    def piece_present?(value)
      !value.nil? && !value.to_s.strip.empty?
    end

    # Re-read the population bytes and refuse to write when they are no longer
    # the digest captured at the start of record. The file stores the loaded
    # population's content_hash, not this digest.
    def require_population_unchanged!(population_sha)
      return if self.class.population_hash(@population_path) == population_sha

      raise Error, "#{PREFIX}: population changed during recording"
    end

    def document(population, image, bgp_build, measures)
      {
        "source" => "crs",
        "bgp_build" => bgp_build,
        "twin_image" => image,
        "population_hash" => population.content_hash,
        "period" => {
          "start" => population.period.begin.iso8601,
          "end" => population.period.end.iso8601
        },
        "measures" => measures
      }
    end

    # The temp file lives beside the destination and replaces it only once
    # the body is complete and ParityTable.load_golden_master accepts it. A
    # rename failure, or a reader rejection, removes the temp file and leaves
    # an existing golden file byte-identical. Cleanup unlinks the temp; it
    # does not rename, so a broken rename cannot touch the destination.
    def atomic_write(path, body, population)
      temp = nil
      renamed = false
      FileUtils.mkdir_p(@out_dir)
      stem = File.basename(path, ".json")
      temp = File.join(@out_dir, ".#{stem}.#{Process.pid}.tmp.json")
      File.binwrite(temp, body)
      require_loadable_golden_master!(temp, population)
      File.rename(temp, path)
      renamed = true
    ensure
      discard_temp(temp) if temp && !renamed
    end

    # The reader is the contract. Its ArgumentError and ParityTable::Error
    # both mean this recording must not be renamed into place.
    def require_loadable_golden_master!(temp, population)
      ParityTable.load_golden_master(temp, population: population)
    rescue ArgumentError, ParityTable::Error => error
      raise Error, "#{PREFIX}: the golden master would not load: #{error.message}", cause: error
    end

    def discard_temp(temp)
      File.unlink(temp)
    rescue Errno::ENOENT
      nil
    end
  end
end
