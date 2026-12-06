# frozen_string_literal: true

require "date"
require "digest"
require "fileutils"
require "json"
require "yaml"
require "rook/crs"
require "rook/ingest"
require_relative "parity_population"
require_relative "population_renderer"

module ParityHarness
  # Cross-EHR parity table (rook#149). One row per implemented measure and one
  # column per platform: rook membership against a CRS golden master. A
  # mismatch is explained only by a cause for the same population and rook
  # direction; anything else fails. A cause on a not-determined cell is
  # ignored. A rendered platform must list every parity id, and a platform
  # with supplemental facts must include a non-empty supplemental feed. A
  # hand-written fixture is never reported as CRS output. A crs-recording
  # names the release, the date (not after today), a report file beside the
  # golden master, and that file's SHA-256. Mismatch lines say golden in/out
  # for a fixture and CRS in/out for a recording. None of the measures defines
  # an exclusion population.
  class ParityTable
    MEASURES = [
      "Poor Glycemic Control",
      "Good Glycemic Control",
      "Controlling High Blood Pressure",
      "Depression Screening 12-17",
      "Depression Screening 18+"
    ].freeze
    PLATFORMS = PopulationRenderer::PLATFORMS
    CAUSES = %w[supplemental-fact rook-bug crs-bug intentional-modernization].freeze
    SOURCES = %w[fixture crs-recording].freeze
    POPULATION_KINDS = %w[denominator numerator].freeze
    ROOK_SIDES = %w[in out].freeze
    PARITY_ID_SYSTEM = PopulationRenderer::PARITY_ID_SYSTEM
    FIXTURE_REASON = "Golden master is a hand-written fixture, not CRS output."
    TOP_KEYS = %w[source description period measures].freeze
    PERIOD_KEYS = %w[start end].freeze
    MEASURE_KEYS = %w[denominator numerator exclusion].freeze
    RECORDING_KEYS = %w[openrpms_release recorded_on report_file report_sha256].freeze
    CAUSE_KEYS = %w[causes].freeze
    CAUSE_ENTRY_KEYS = %w[measure platform population rook parity_ids cause note].freeze

    class Error < StandardError; end
    class UnexplainedMismatch < Error; end
    class StaleCause < Error; end
    class Drift < Error; end

    GoldenMaster = Data.define(:source, :description, :period, :measures, :recording)
    Membership = Data.define(:denominator, :numerator)
    RecordedCause = Data.define(:cause, :note, :population, :rook)

    class CauseBook
      def initialize(index) = @index = index

      def lookup(measure, platform, parity_id, population)
        @index[[ measure, platform, parity_id, population ]]
      end

      def each_recorded
        @index.each do |(measure, platform, parity_id, population), recorded|
          yield measure, platform, parity_id, population, recorded
        end
      end
    end

    class << self
      def load_golden_master(path, population:)
        data = read_yaml(path)
        source = source_of(data, path)
        reject_recording_on_fixture!(data, source, path)
        unknown_keys!(data, golden_top_keys(source), path, "golden master")
        description = description_of(data, path)
        period = period_of(data, path, population)
        measures = measures_of(data, path, population)
        recording = source == "crs-recording" ? recording_of(data, path) : nil
        GoldenMaster.new(
          source: source, description: description, period: period,
          measures: measures.freeze, recording: recording
        )
      end

      def load_causes(path, population:)
        data = read_yaml(path)
        unknown_keys!(data, CAUSE_KEYS, path, "causes file")
        rows = data["causes"]
        problem!(path, "causes is not a list") unless rows.is_a?(Array)

        index = {}
        rows.each { |raw| record_cause(raw, path, population, index) }
        CauseBook.new(index)
      end

      def generate(population:, renderings_root:, golden_master_path:, causes_path:)
        causes = load_causes(causes_path, population: population)
        golden_missing = !File.file?(golden_master_path)
        golden = golden_missing ? nil : load_golden_master(golden_master_path, population: population)
        rendered = load_rendered(population, renderings_root)
        cells, crs = build_rows(golden, golden_missing, golden_master_path, rendered)
        reject_bad_causes!(causes, cells)
        new(
          source: golden&.source, description: golden&.description, recording: golden&.recording,
          period_start: population.period.begin, period_end: population.period.end,
          golden_basename: File.basename(golden_master_path),
          cells: cells, crs: crs,
          incomplete_reasons: incomplete_reasons_for(golden, golden_missing, golden_master_path, rendered)
        )
      end

      def compare(committed_hash, regenerated_hash)
        left = committed_hash.is_a?(Hash) ? committed_hash : {}
        right = regenerated_hash.is_a?(Hash) ? regenerated_hash : {}
        diffs = top_level_diffs(left, right)
        diffs.concat(measure_diffs(left["measures"], right["measures"]))
        diffs.concat(measure_row_shape_diffs(left["measures"], right["measures"]))
        diffs.unshift("top-level document differs") unless committed_hash.is_a?(Hash) && regenerated_hash.is_a?(Hash)
        diffs << "documents differ" if diffs.empty? && committed_hash != regenerated_hash
        diffs
      end

      def check!(committed_dir:, **generate_args)
        table = generate(**generate_args)
        json_path = File.join(committed_dir, "parity_table.json")
        md_path = File.join(committed_dir, "parity_table.md")
        missing = [ [ "parity_table.json", json_path ], [ "parity_table.md", md_path ] ].reject { |_name, path|
          File.file?(path)
        }
        problem = missing.map(&:first)
        raise Drift, "committed parity table is missing #{problem.join(", ")}" if problem.any?

        diffs = compare(parse_committed_json(json_path), table.to_h)
        markdown = File.read(md_path, encoding: "UTF-8")
        diffs << "parity_table.md differs" unless markdown == table.to_markdown
        raise Drift, diffs.join("\n") if diffs.any?

        table
      end

      private

      def read_yaml(path)
        text = File.read(path, encoding: "UTF-8")
        stream = Psych.parse_stream(text)
        reject_multiple_documents!(path, stream)
        reject_duplicate_keys!(path, stream)
        data = YAML.safe_load(text, permitted_classes: [ Date ], aliases: false)
        problem!(path, "did not contain a document") unless data.is_a?(Hash)

        data
      rescue Errno::ENOENT
        problem!(path, "does not exist")
      rescue Psych::AliasesNotEnabled, Psych::BadAlias => error
        problem!(path, "repeats a YAML node via an alias, which is not allowed (#{error.message})")
      rescue Psych::DisallowedClass, Psych::SyntaxError => error
        problem!(path, "YAML problem: #{error.message}")
      end

      def reject_multiple_documents!(path, stream)
        count = stream.children.count { |node| node.is_a?(Psych::Nodes::Document) }
        return if count <= 1

        problem!(path, "contains more than one YAML document")
      end

      def reject_duplicate_keys!(path, stream)
        keys = duplicate_mapping_keys(stream)
        return if keys.empty?

        problem!(path, "has duplicate YAML mapping key #{keys.first.inspect}")
      end

      def duplicate_mapping_keys(node, found = [])
        case node
        when Psych::Nodes::Stream, Psych::Nodes::Document, Psych::Nodes::Sequence
          node.children.each { |child| duplicate_mapping_keys(child, found) }
        when Psych::Nodes::Mapping
          seen = {}
          node.children.each_slice(2) do |key_node, value_node|
            name = key_node.is_a?(Psych::Nodes::Scalar) ? key_node.value : nil
            if !name.nil? && seen[name]
              found << name
            elsif !name.nil?
              seen[name] = true
            end
            duplicate_mapping_keys(value_node, found) if value_node
          end
        end
        found
      end

      def problem!(path, detail)
        raise ArgumentError, "#{path} #{detail}"
      end

      def unknown_keys!(record, allowed, path, owner)
        unknown = record.keys.map(&:to_s) - allowed
        return if unknown.empty?

        problem!(path, "#{owner} has unknown key #{unknown.sort.first.inspect}")
      end

      def source_of(data, path)
        source = data["source"]
        return source if SOURCES.include?(source)

        problem!(path, "source #{source.inspect} is not fixture or crs-recording")
      end

      def golden_top_keys(source)
        source == "crs-recording" ? (TOP_KEYS + %w[recording]) : TOP_KEYS
      end

      def reject_recording_on_fixture!(data, source, path)
        return unless source == "fixture" && data.key?("recording")

        problem!(path, "recording is not allowed when source is fixture")
      end

      def recording_of(data, path)
        recording = data["recording"]
        problem!(path, "crs-recording is missing recording") unless recording.is_a?(Hash)

        unknown_keys!(recording, RECORDING_KEYS, path, "recording")
        missing = RECORDING_KEYS.reject { |key| recording.key?(key) }
        problem!(path, "recording is missing #{missing.first}") if missing.any?

        release = recording_release(recording, path)
        recorded_on = recording_date(recording, path)
        sha = recording_sha(recording, path)
        report_file = recording_report_file(recording, path, sha)

        {
          "openrpms_release" => release,
          "recorded_on" => recorded_on,
          "report_file" => report_file,
          "report_sha256" => sha
        }.freeze
      end

      def recording_release(recording, path)
        release = recording["openrpms_release"]
        return release if release.is_a?(String) && !release.strip.empty?

        problem!(path, "recording openrpms_release must be a non-empty string")
      end

      def recording_date(recording, path)
        recorded_on = date_of(recording["recorded_on"], path, "recorded_on")
        if recorded_on > Date.today
          problem!(path, "recording recorded_on #{recorded_on.iso8601} is after today")
        end

        recorded_on.iso8601
      end

      def recording_sha(recording, path)
        sha = recording["report_sha256"]
        return sha if sha.is_a?(String) && sha.match?(/\A[0-9a-f]{64}\z/)

        problem!(path, "recording report_sha256 must be 64 lowercase hex characters")
      end

      def recording_report_file(recording, path, sha)
        value = recording["report_file"]
        unless value.is_a?(String) && !value.empty?
          problem!(path, "recording report_file must be a non-empty relative path")
        end
        problem!(path, "recording report_file #{value} is absolute") if absolute_report_path?(value)
        problem!(path, "recording report_file #{value} contains ..") if report_path_has_parent?(value)

        resolved = File.expand_path(value, File.dirname(path))
        problem!(path, "recording report_file #{value} does not exist") unless File.file?(resolved)

        actual = Digest::SHA256.file(resolved).hexdigest
        return value if actual == sha

        problem!(path, "recording report_sha256 does not match report file #{value}")
      end

      def absolute_report_path?(value)
        File.absolute_path?(value)
      end

      def report_path_has_parent?(value)
        value.split(File::SEPARATOR).include?("..")
      end

      def description_of(data, path)
        description = data["description"]
        return description if description.is_a?(String) && !description.strip.empty?

        problem!(path, "is missing description")
      end

      def period_of(data, path, population)
        period = data["period"]
        problem!(path, "period is missing") unless period.is_a?(Hash)

        unknown_keys!(period, PERIOD_KEYS, path, "period")
        start_date = date_of(period["start"], path, "period start")
        end_date = date_of(period["end"], path, "period end")
        pop_start = population.period.begin
        pop_end = population.period.end
        return start_date..end_date if start_date == pop_start && end_date == pop_end

        problem!(path, "period #{start_date.iso8601}..#{end_date.iso8601} does not equal the population period")
      end

      def date_of(value, path, label)
        return value if value.is_a?(Date)

        Date.iso8601(value.to_s)
      rescue Date::Error, ArgumentError, TypeError
        problem!(path, "has unparseable #{label}: #{value.inspect}")
      end

      def measures_of(data, path, population)
        raw = data["measures"]
        problem!(path, "measures is missing") unless raw.is_a?(Hash)

        parsed = raw.to_h { |label, row| [ label, measure_row(label, row, path, population) ] }
        MEASURES.each_with_object({}) do |label, ordered|
          ordered[label] = parsed[label] if parsed.key?(label)
        end
      end

      def measure_row(label, row, path, population)
        problem!(path, "measure #{label.inspect} is not a record") unless row.is_a?(Hash)
        problem!(path, "measure #{label.inspect} is not an implemented measure") unless MEASURES.include?(label)

        unknown_keys!(row, MEASURE_KEYS, path, "measure #{label.inspect}")
        reject_exclusion!(label, row, path)
        denominator = parity_list(row["denominator"], path, label, "denominator", population)
        if denominator.empty?
          problem!(path, "measure #{label} denominator is empty and verifies nothing")
        end
        numerator = parity_list(row["numerator"], path, label, "numerator", population)
        outside = numerator.reject { |id| denominator.include?(id) }
        if outside.any?
          problem!(path, "measure #{label} numerator parity id #{outside.first} is not in the denominator")
        end

        Membership.new(denominator: denominator.sort.freeze, numerator: numerator.sort.freeze)
      end

      def reject_exclusion!(label, row, path)
        return unless row.key?("exclusion")

        problem!(path, "measure #{label} has an exclusion key but defines no exclusion population")
      end

      def parity_list(values, path, label, field, population)
        problem!(path, "measure #{label} is missing #{field}") if values.nil?
        problem!(path, "measure #{label} #{field} is not a list") unless values.is_a?(Array)

        seen = {}
        values.map { |value|
          id = parity_id_in_population(value, path, "measure #{label} #{field}", population)
          problem!(path, "measure #{label} #{field} repeats parity id #{id}") if seen[id]

          seen[id] = true
          id
        }
      end

      def parity_id_in_population(value, path, owner, population)
        unless value.is_a?(String) && population.parity_ids.include?(value)
          problem!(path, "#{owner} parity id #{value.inspect} is not in the population")
        end

        value
      end

      def record_cause(raw, path, population, index)
        problem!(path, "cause entry is not a record") unless raw.is_a?(Hash)

        unknown_keys!(raw, CAUSE_ENTRY_KEYS, path, "cause entry")
        measure = cause_measure(raw, path)
        platform = cause_platform(raw, path)
        kind = cause_population(raw, path)
        rook_side = cause_rook(raw, path)
        cause = cause_token(raw, path)
        note = cause_note(raw, path, measure, platform)
        ids = cause_ids(raw, path, population, measure, platform)
        recorded = RecordedCause.new(cause: cause, note: note, population: kind, rook: rook_side)
        ids.each do |parity_id|
          key = [ measure, platform, parity_id, kind ]
          if index.key?(key)
            problem!(path, "records #{measure} #{platform} #{parity_id} #{kind} twice")
          end

          index[key] = recorded
        end
      end

      def cause_population(raw, path)
        problem!(path, "cause is missing population") unless raw.key?("population")

        kind = raw["population"]
        return kind if POPULATION_KINDS.include?(kind)

        problem!(path, "cause population #{kind.inspect} is not denominator or numerator")
      end

      def cause_rook(raw, path)
        problem!(path, "cause is missing rook") unless raw.key?("rook")

        side = raw["rook"]
        return side if ROOK_SIDES.include?(side)

        problem!(path, "cause rook #{side.inspect} is not in or out")
      end

      def cause_measure(raw, path)
        measure = raw["measure"]
        return measure if MEASURES.include?(measure)

        problem!(path, "cause measure #{measure.inspect} is not an implemented measure")
      end

      def cause_platform(raw, path)
        platform = raw["platform"]
        return platform if PLATFORMS.include?(platform)

        problem!(path, "cause platform #{platform.inspect} is not a known platform")
      end

      def cause_token(raw, path)
        cause = raw["cause"]
        return cause if CAUSES.include?(cause)

        problem!(path, "cause #{cause.inspect} is not an allowed cause")
      end

      def cause_note(raw, path, measure, platform)
        note = raw["note"]
        problem!(path, "cause for #{measure} on #{platform} is missing a note") unless raw.key?("note")
        problem!(path, "cause for #{measure} on #{platform} has an empty note") unless note.is_a?(String) && !note.strip.empty?
        if note.include?("\n") || note.include?("\r") || note.include?("|")
          problem!(path, "cause note for #{measure} on #{platform} contains a newline, carriage return, or |")
        end

        note
      end

      def cause_ids(raw, path, population, measure, platform)
        ids = raw["parity_ids"]
        problem!(path, "cause for #{measure} on #{platform} is missing parity_ids") unless raw.key?("parity_ids")
        problem!(path, "cause for #{measure} on #{platform} has empty parity_ids") unless ids.is_a?(Array) && ids.any?

        ids.map { |value| parity_id_in_population(value, path, "cause", population) }
      end

      def load_rendered(population, root)
        renderer = PopulationRenderer.new(population)
        PLATFORMS.each_with_object({}) do |platform, out|
          next unless File.directory?(File.join(root, platform, "primary_fhir"))

          require_supplemental_feed!(platform, root)
          resources = Rook::Ingest.load(*renderer.feeds_for(platform, root: root))
          out[platform] = rook_by_measure(resources, population, platform)
        end
      end

      def require_supplemental_feed!(platform, root)
        return if PopulationRenderer::SUPPLEMENTAL_FACTS.fetch(platform).empty?
        return if supplemental_feed?(platform, root)

        raise ArgumentError, "#{platform} supplemental feed is missing or empty"
      end

      def supplemental_feed?(platform, root)
        dir = File.join(root, platform, "supplemental")
        return false unless File.directory?(dir)

        Dir.glob(File.join(dir, "*.ndjson")).any? { |path| ndjson_row?(path) }
      end

      def ndjson_row?(path)
        File.foreach(path).any? { |line| !line.strip.empty? }
      end

      def rook_by_measure(resources, population, platform)
        mapping = parity_id_by_fhir_id(resources, population, platform)
        report = Rook::Crs::NationalGpraReport.new(resources: resources, period: population.period)
        MEASURES.to_h { |label| [ label, membership_sets(report, label, mapping) ] }
      end

      def parity_id_by_fhir_id(resources, population, platform)
        by_fhir = {}
        by_parity = {}
        resources.each do |resource|
          next unless resource["resourceType"] == "Patient"

          fhir_id = resource["id"].to_s
          raise ArgumentError, "#{platform} Patient lacks an id" if fhir_id.empty?

          parity_id = one_parity_id(resource, platform, fhir_id)
          if by_parity.key?(parity_id)
            raise ArgumentError, "#{platform} parity id #{parity_id} is on more than one Patient"
          end

          by_parity[parity_id] = fhir_id
          by_fhir[fhir_id] = parity_id
        end
        require_whole_population!(platform, by_parity.keys, population)
        by_fhir
      end

      def require_whole_population!(platform, found_ids, population)
        expected = population.parity_ids
        missing = expected - found_ids
        extra = found_ids - expected
        return if missing.empty? && extra.empty?

        parts = []
        parts << "missing #{missing.sort.join(" ")}" if missing.any?
        parts << "extra #{extra.sort.join(" ")}" if extra.any?
        raise ArgumentError, "#{platform} Patient parity ids differ from the population: #{parts.join("; ")}"
      end

      def one_parity_id(patient, platform, fhir_id)
        values = Array(patient["identifier"]).filter_map { |ident|
          next unless ident.is_a?(Hash) && ident["system"] == PARITY_ID_SYSTEM

          ident["value"]
        }
        if values.size == 1 && values.first.is_a?(String) && !values.first.empty?
          return values.first
        end

        raise ArgumentError, "#{platform} Patient/#{fhir_id} lacks exactly one parity id"
      end

      def membership_sets(report, label, mapping)
        sets = { denominator: [], numerator: [] }
        mapping.each do |fhir_id, parity_id|
          sets[:denominator] << parity_id if report.in_denominator?(fhir_id, label)
          sets[:numerator] << parity_id if report.in_numerator?(fhir_id, label)
        end
        sets.each_value(&:sort!)
        sets
      end

      def build_rows(golden, golden_missing, golden_path, rendered)
        basename = File.basename(golden_path)
        crs = {}
        cells = {}
        MEASURES.each do |measure|
          present = !golden.nil? && golden.measures.key?(measure)
          crs[measure] = present ? crs_counts(golden.measures.fetch(measure)) : nil
          cells[measure] = PLATFORMS.to_h { |platform|
            [ platform, build_cell(measure, platform, rendered, golden, golden_missing, basename, present) ]
          }
        end
        [ cells, crs ]
      end

      def build_cell(measure, platform, rendered, golden, golden_missing, basename, present)
        reason = undetermined_reason(platform, rendered.key?(platform), golden_missing, basename, measure, present)
        return { "status" => "not determined", "reason" => reason } if reason

        sets = rendered.fetch(platform).fetch(measure)
        mismatches = membership_diffs(sets, golden.measures.fetch(measure))
        {
          "status" => "determined",
          "numerator" => sets[:numerator].size,
          "denominator" => sets[:denominator].size,
          "exclusion" => nil,
          "mismatch_count" => mismatches.map { |row| row["parity_id"] }.uniq.size,
          "mismatches" => mismatches
        }
      end

      def undetermined_reason(platform, rendered, golden_missing, basename, measure, present)
        parts = []
        parts << "no rendering for #{platform}" unless rendered
        if golden_missing
          parts << "golden master missing: #{basename}"
        elsif !present
          parts << "golden master has no #{measure}"
        end
        parts.empty? ? nil : parts.join("; ")
      end

      def crs_counts(membership)
        {
          "numerator" => membership.numerator.size,
          "denominator" => membership.denominator.size,
          "exclusion" => nil
        }
      end

      def membership_diffs(rook, crs)
        ids = (rook[:denominator] + rook[:numerator] + crs.denominator + crs.numerator).uniq.sort
        ids.flat_map { |parity_id|
          POPULATION_KINDS.filter_map { |kind|
            rook_in = rook[kind.to_sym].include?(parity_id)
            crs_in = crs.public_send(kind).include?(parity_id)
            next if rook_in == crs_in

            { "parity_id" => parity_id, "population" => kind, "rook" => rook_in, "crs" => crs_in }
          }
        }
      end

      def reject_bad_causes!(causes, cells)
        stale = stale_causes(causes, cells)
        raise_named!(StaleCause, "stale cause", stale) if stale.any?

        unexplained = attach_causes!(causes, cells)
        raise_named!(UnexplainedMismatch, "unexplained mismatch", unexplained) if unexplained.any?
      end

      # A cause is stale when that population has no mismatch row on a determined
      # cell. A row in the same population with the other rook direction does not
      # explain the mismatch and is not stale: the mismatch stays unexplained.
      def stale_causes(causes, cells)
        stale = []
        causes.each_recorded do |measure, platform, parity_id, population, _recorded|
          record = cells.dig(measure, platform)
          next if record.nil? || record["status"] != "determined"
          next if mismatch_row?(record, parity_id, population)

          stale << [ measure, platform, parity_id, population ]
        end
        sort_quads(stale)
      end

      def mismatch_row?(record, parity_id, population)
        record["mismatches"].any? { |row|
          row["parity_id"] == parity_id && row["population"] == population
        }
      end

      def attach_causes!(causes, cells)
        missing = []
        MEASURES.each do |measure|
          PLATFORMS.each do |platform|
            record = cells.fetch(measure).fetch(platform)
            next unless record["status"] == "determined"

            record["mismatches"].each do |row|
              recorded = causes.lookup(measure, platform, row["parity_id"], row["population"])
              if recorded && recorded.rook == rook_direction(row["rook"])
                row["cause"] = recorded.cause
                row["note"] = recorded.note
              else
                missing << [ measure, platform, row["parity_id"], row["population"] ]
              end
            end
          end
        end
        sort_quads(missing).uniq
      end

      def rook_direction(in_population)
        in_population ? "in" : "out"
      end

      def sort_quads(quads)
        quads.sort_by { |measure, platform, parity_id, population|
          [
            MEASURES.index(measure) || MEASURES.size,
            PLATFORMS.index(platform) || PLATFORMS.size,
            parity_id,
            POPULATION_KINDS.index(population) || POPULATION_KINDS.size
          ]
        }
      end

      def raise_named!(klass, label, quads)
        body = quads.map { |measure, platform, parity_id, population|
          "#{measure} #{platform} #{parity_id} #{population}"
        }
        raise klass, "#{label}:\n#{body.join("\n")}"
      end

      def incomplete_reasons_for(golden, golden_missing, golden_path, rendered)
        reasons = []
        reasons << FIXTURE_REASON if golden&.source == "fixture"
        reasons << "golden master missing: #{File.basename(golden_path)}" if golden_missing
        (PLATFORMS - rendered.keys).each { |platform| reasons << "no rendering for #{platform}" }
        if golden
          (MEASURES - golden.measures.keys).each { |measure| reasons << "golden master has no #{measure}" }
        end
        reasons
      end

      def top_level_diffs(left, right)
        keys = ((left.keys | right.keys) - [ "measures" ]).sort
        keys.filter_map { |key|
          next if left[key] == right[key]

          "top-level key #{key} differs"
        }
      end

      def measure_diffs(left_rows, right_rows)
        left_index = index_rows(left_rows)
        right_index = index_rows(right_rows)
        labels = order_known(MEASURES, left_index.keys | right_index.keys)
        labels.flat_map { |label| diffs_for_measure(label, left_index[label], right_index[label]) }
      end

      def index_rows(rows)
        Array(rows).each_with_object({}) do |row, map|
          next unless row.is_a?(Hash) && row["measure"]

          map[row["measure"]] = row
        end
      end

      def order_known(preferred, values)
        (preferred & values) + (values - preferred).sort
      end

      def diffs_for_measure(label, left, right)
        return [ "measure #{label} differs" ] if left.nil? || right.nil?

        diffs = []
        diffs << "measure #{label} differs" if row_without_cells(left) != row_without_cells(right)
        diffs.concat(cell_diffs(label, left["cells"], right["cells"]))
        diffs
      end

      def row_without_cells(row)
        row.reject { |key, _value| key == "cells" }
      end

      def cell_diffs(label, left_cells, right_cells)
        left_cells = {} unless left_cells.is_a?(Hash)
        right_cells = {} unless right_cells.is_a?(Hash)
        platforms = order_known(PLATFORMS, left_cells.keys | right_cells.keys)
        platforms.filter_map { |platform|
          next if left_cells[platform] == right_cells[platform]

          "#{label} #{platform} differs"
        }
      end

      def measure_row_shape_diffs(left_rows, right_rows)
        measure_row_problems("committed", left_rows) + measure_row_problems("regenerated", right_rows)
      end

      def measure_row_problems(side, rows)
        return [] if rows.nil?
        return [ "#{side} measures is not a list" ] unless rows.is_a?(Array)

        seen = {}
        rows.each_with_index.with_object([]) do |(row, index), problems|
          label = row.is_a?(Hash) ? row["measure"] : nil
          unless label.is_a?(String) && !label.empty?
            problems << "#{side} measures row #{index + 1} has no measure key"
            next
          end
          problems << "duplicate #{side} measure row #{label}" if seen[label]
          seen[label] = true
        end
      end

      def parse_committed_json(path)
        JSON.parse(File.read(path, encoding: "UTF-8"))
      rescue JSON::ParserError => error
        raise Drift, "parity_table.json could not be parsed: #{error.message}"
      end
    end

    attr_reader :incomplete_reasons

    def initialize(source:, description:, recording:, period_start:, period_end:, golden_basename:, cells:, crs:,
      incomplete_reasons:)
      @source = source
      @description = description
      @recording = recording
      @period_start = period_start
      @period_end = period_end
      @golden_basename = golden_basename
      @cells = cells
      @crs = crs
      @incomplete_reasons = incomplete_reasons.freeze
      freeze
    end

    def complete? = incomplete_reasons.empty?

    def cell(measure, platform)
      @cells.fetch(measure).fetch(platform)
    end

    def to_h
      {
        "golden_master" => golden_master_hash,
        "period" => { "start" => @period_start.iso8601, "end" => @period_end.iso8601 },
        "complete" => complete?,
        "incomplete_reasons" => incomplete_reasons.dup,
        "platforms" => PLATFORMS.dup,
        "measures" => MEASURES.map { |label| measure_hash(label) }
      }
    end

    def to_markdown
      lines = [
        "# Cross-EHR parity table",
        "",
        provenance_line,
        "",
        "Period: #{@period_start.iso8601} to #{@period_end.iso8601}.",
        "",
        "Complete: #{complete? ? "yes" : "no"}",
        "",
        *markdown_table,
        "",
        "## Mismatches",
        "",
        *mismatch_section,
        *incomplete_section
      ]
      "#{lines.join("\n")}\n"
    end

    def write(dir)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "parity_table.json"), "#{JSON.pretty_generate(to_h)}\n")
      File.write(File.join(dir, "parity_table.md"), to_markdown)
    end

    private

    def measure_hash(label)
      { "measure" => label, "crs" => @crs[label], "cells" => @cells.fetch(label) }
    end

    def golden_master_hash
      record = { "source" => @source, "description" => @description }
      record["recording"] = @recording if @source == "crs-recording"
      record
    end

    def provenance_line
      case @source
      when "fixture" then "Golden master: hand-written fixture, not CRS output."
      when "crs-recording"
        "Golden master: crs-recording openrpms_release #{@recording.fetch("openrpms_release")} " \
          "recorded_on #{@recording.fetch("recorded_on")} report_file #{@recording.fetch("report_file")} " \
          "report_sha256 #{@recording.fetch("report_sha256")}."
      else "Golden master missing: #{@golden_basename}."
      end
    end

    def markdown_table
      header = "| Measure | #{PLATFORMS.join(" | ")} |"
      rule = "| --- | #{Array.new(PLATFORMS.size, "---").join(" | ")} |"
      rows = MEASURES.map { |label|
        values = PLATFORMS.map { |platform| markdown_cell(cell(label, platform)) }
        "| #{label} | #{values.join(" | ")} |"
      }
      [ header, rule, *rows ]
    end

    def markdown_cell(record)
      return "not determined" unless record["status"] == "determined"

      count = record["mismatch_count"]
      "N #{record["numerator"]} / D #{record["denominator"]} / E n/a · #{count} mismatched"
    end

    def mismatch_section
      lines = []
      MEASURES.each do |measure|
        PLATFORMS.each do |platform|
          record = cell(measure, platform)
          next unless record["status"] == "determined"

          record["mismatches"].each { |row| lines << mismatch_line(measure, platform, row) }
        end
      end
      lines.empty? ? [ "None." ] : lines
    end

    def mismatch_line(measure, platform, row)
      rook = row["rook"] ? "in" : "out"
      other = row["crs"] ? "in" : "out"
      side = @source == "crs-recording" ? "CRS" : "golden"
      "- #{measure} | #{platform} | #{row["parity_id"]} | #{row["population"]} | " \
        "rook #{rook} | #{side} #{other} | #{row["cause"]} | #{row["note"]}"
    end

    def incomplete_section
      return [] if incomplete_reasons.empty?

      [ "", "## Incomplete", "", *incomplete_reasons.map { |reason| "- #{reason}" } ]
    end
  end
end
