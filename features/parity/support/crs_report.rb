# frozen_string_literal: true

require "date"
require_relative "crs_twin"
require "rpms_rpc/api/crs"
require "rpms_rpc/api/ddr_fileman"
require "rpms_rpc/api/taxonomy"

module ParityHarness
  # Runs the CRS National GPRA patient lists for a period and reads
  # per-patient membership back (rook#146). Every CRS call goes through
  # RpmsRpc::Crs as the operator. The two site-configuration writes are the
  # stock RPCs the CRS client sends, through the operator's broker client.
  # The harness authors no M and runs none.
  class CrsReport
    class Error < StandardError; end
    class OutputError < Error; end
    class NotConfigured < Error; end

    # One implemented measure. lists: role => { list ien => list name }.
    # Roles are :numerator, :denominator (the lists that together cover the
    # denominator), and :exclusion.
    Measure = Data.define(:name, :indicator, :denominator_code, :lists)

    GLYCEMIC_CONTROL = Measure.new(
      name: "Diabetes: Glycemic Control",
      indicator: 3,
      denominator_code: "UPDM",
      lists: {
        numerator: { 4 => "Poor Glycemic Control (GPRA)" }.freeze,
        denominator: { 2 => "Documented A1c", 3 => "No Documented A1c" }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    MEASURES = [ GLYCEMIC_CONTROL ].freeze

    TAXONOMY_NAME = "ZZROOK PARITY COMMUNITIES"
    TAXONOMY_DESCRIPTION = "synthetic parity community taxonomy"
    BASELINE_YEAR = 2010
    POPULATION = :aian
    WAIT_INTERVAL = 5
    LIST_FILE = "90569.06"
    LIST_DESCRIPTION_FIELD = "1101"
    COMMUNITY_FILE = "9999999.05"
    HRN_FILE = "9000001.41"
    BQI_CONTEXT = "BQIRPC"
    BQI_RPC = "BQI UPDATE COMM TAXONOMY"
    SITE_RPC = "BGPG 25 SAVE SITE PARAMETERS"
    FIELD_SEP = "\x1c"
    GROUP_SEP = "\x1d"

    def initialize(twin, clock: nil)
      @twin = twin
      @clock = clock
    end

    # Queues every list of every measure, waits, and parses the output.
    # period is an inclusive Range of Dates covering exactly one year.
    def run(period:, measures: MEASURES, timeout: 900)
      validate_period!(period)
      name = report_name
      begin
        @twin.as_operator do |client|
          taxonomy = division_taxonomy!(client.division.fetch(:ien))
          descriptions = descriptions_for(measures)
          queued = queue_lists(taxonomy, name, measures, period)
          report_ien = report_ien!(queued, name)
          RpmsRpc::Crs.wait_for_report(report_ien, timeout: timeout, interval: WAIT_INTERVAL)
          lines = RpmsRpc::Crs.report_output(report_ien)
          self.class.parse(lines, measures: measures, descriptions: descriptions)
        end
      rescue RpmsRpc::Crs::Error => e
        raise Error, "CRS report #{name}: #{e.message}"
      end
    end

    # The community taxonomy the operator division already uses, when
    # +community+ is one of its members, or a new one holding +community+
    # when the division has none. Returns { ien:, name: }.
    def ensure_site!(community:)
      raise Error, "community name is required" if community.nil? || community.to_s.strip.empty?

      @twin.as_operator do |client|
        division_ien = client.division.fetch(:ien)
        existing = read_taxonomy(division_ien)
        if existing
          verified_member_taxonomy(existing, community)
        else
          community_ien = community_ien!(community)
          taxonomy_ien = create_taxonomy(client, community_ien)
          save_site_parameters(client, division_ien, taxonomy_ien)
          read_back_taxonomy(division_ien, taxonomy_ien)
        end
      end
    end

    # The patient's health record number at the operator's division.
    def hrn(dfn)
      @twin.as_operator do |client|
        division_ien = client.division.fetch(:ien)
        rows = RpmsRpc::DdrFileman.list_all(file: HRN_FILE, iens: ",#{dfn},", fields: "@;.01I;.02", xref: "#")
        raise Error, "no health record number reply for patient #{dfn}" if rows.nil?

        row = rows.find { |entry| same_ien?(entry[:ien], division_ien) }
        raise Error, "no health record number for patient #{dfn} at division #{division_ien}" if row.nil?

        pieces = row[:pieces]
        unless pieces.is_a?(Array) && same_ien?(pieces[0], division_ien)
          raise Error, "health record number row for patient #{dfn} does not belong to division #{division_ien}"
        end

        value = pieces[1]
        if value.nil? || value.to_s.strip.empty?
          raise Error, "no health record number for patient #{dfn} at division #{division_ien}"
        end

        value.to_s.strip
      end
    end

    # Pure parser. descriptions: { list ien => description }. The result is
    # plain data (Strings, Integers, Arrays, Hashes) a recorder can write.
    def self.parse(lines, measures:, descriptions:)
      Parser.new(lines, measures, descriptions).call
    end

    private

    def validate_period!(period)
      return if one_year?(period)

      raise ArgumentError, "period must be an inclusive Range of Dates covering one year (got #{period.inspect})"
    end

    def one_year?(period)
      period.is_a?(Range) && period.begin.instance_of?(Date) && period.end.instance_of?(Date) &&
        period.end == period.begin.next_year - 1
    end

    def report_name
      "ZZROOK PARITY #{timestamp.strftime("%H%M%S")}"
    end

    def timestamp
      return Time.now if @clock.nil?

      time = @clock.now
      raise Error, "clock.now must return a time" unless time.respond_to?(:strftime)

      time
    end

    def division_taxonomy!(division_ien)
      read_taxonomy(division_ien) ||
        raise(NotConfigured, "no CRS site parameters for division #{division_ien}")
    end

    def read_taxonomy(division_ien)
      entry = site_entry(division_ien)
      return nil if entry.nil?

      tax = entry[:community_taxonomy]
      return nil unless tax.is_a?(Hash) && positive_ien?(tax[:ien]) && present?(tax[:name])

      { ien: tax[:ien], name: tax[:name] }
    end

    # An existing taxonomy is usable only when its members are communities
    # and one member's low value is +community+. A taxonomy that cannot be
    # read, or that points at another file, is an error and writes nothing.
    def verified_member_taxonomy(taxonomy, community)
      name = taxonomy.fetch(:name)
      listing = taxonomy_members(name)
      file = listing[:file]
      unless file == COMMUNITY_FILE
        raise Error, "taxonomy #{name} members are file #{file.inspect}, not #{COMMUNITY_FILE}"
      end
      return taxonomy if listing[:members].any? { |member| member[:low] == community }

      raise NotConfigured, "taxonomy #{name} does not include community #{community}"
    end

    def taxonomy_members(name)
      RpmsRpc::Taxonomy.members(name)
    rescue RpmsRpc::Taxonomy::NotFoundError => e
      raise Error, "taxonomy #{name}: #{e.message}"
    end

    def read_back_taxonomy(division_ien, taxonomy_ien)
      entry = site_entry(division_ien)
      raise NotConfigured, "no CRS site parameters for division #{division_ien}" if entry.nil?

      tax = entry[:community_taxonomy]
      unless tax.is_a?(Hash) && same_ien?(tax[:ien], taxonomy_ien)
        found = tax.is_a?(Hash) ? tax[:ien].inspect : "none"
        raise Error, "CRS site parameters for division #{division_ien} point at taxonomy #{found}, not #{taxonomy_ien}"
      end

      name = tax[:name]
      raise Error, "CRS site parameters taxonomy #{taxonomy_ien} has no name" unless present?(name)

      { ien: tax[:ien], name: name }
    end

    def site_entry(division_ien)
      entries = RpmsRpc::Crs.site_parameters
      raise Error, "CRS site parameters returned no reply" if entries.nil?

      entries.find { |row| same_ien?(row.dig(:location, :ien), division_ien) }
    end

    def descriptions_for(measures)
      descriptions = {}
      each_list(measures) do |ien, _name, _measure, _role|
        descriptions[ien] = list_description(ien)
      end
      descriptions
    end

    def list_description(ien)
      entry = RpmsRpc::DdrFileman.gets_entry(file: LIST_FILE, iens: "#{ien},", fields: LIST_DESCRIPTION_FIELD)
      text = entry.dig(:fields, LIST_DESCRIPTION_FIELD, :text) if entry.is_a?(Hash) && entry[:error] != true
      joined = text.is_a?(Array) ? text.join(" ") : nil
      raise Error, "patient list #{ien} has no description" if joined.nil? || joined.strip.empty?

      joined
    end

    def each_list(measures)
      measures.each do |measure|
        %i[numerator denominator exclusion].each do |role|
          measure.lists.fetch(role).each { |ien, name| yield ien, name, measure, role }
        end
      end
    end

    def queue_lists(taxonomy, name, measures, period)
      lists = {}
      measures.each do |measure|
        iens = %i[numerator denominator exclusion].flat_map { |role| measure.lists.fetch(role).keys }
        raise ArgumentError, "#{measure.name} names no patient list" if iens.empty?
        raise ArgumentError, "indicator #{measure.indicator} is given more than once" if lists.key?(measure.indicator)

        lists[measure.indicator] = iens
      end
      RpmsRpc::Crs.queue_patient_lists(
        community_taxonomy: taxonomy.fetch(:ien),
        name: name,
        lists: lists,
        period: { ends: period.end },
        baseline_year: BASELINE_YEAR,
        population: POPULATION
      )
    end

    def report_ien!(queued, name)
      unless queued.is_a?(Hash) && queued.key?(:report_ien)
        raise Error, "CRS report #{name} was queued without an ien"
      end

      queued.fetch(:report_ien)
    end

    def community_ien!(name)
      rows = RpmsRpc::DdrFileman.list_all(file: COMMUNITY_FILE, fields: "@;.01", part: name, xref: "B")
      raise Error, "community lookup for #{name.inspect} returned no reply" if rows.nil?

      matches = rows.select { |row| row[:pieces].is_a?(Array) && row[:pieces].first == name }
      raise Error, "no community #{name.inspect} on the twin" if matches.empty?
      raise Error, "community #{name.inspect} matches more than one entry" if matches.size > 1

      ien = matches.first.fetch(:ien)
      raise Error, "community #{name.inspect} has no ien" unless positive_ien?(ien)

      ien
    end

    def create_taxonomy(client, community_ien)
      parms = [
        "AMQQTNAR=#{TAXONOMY_NAME}",
        "AMQBDSC=#{TAXONOMY_DESCRIPTION}",
        "AMQQCOMM=#{GROUP_SEP}#{community_ien}#{GROUP_SEP}"
      ].join(FIELD_SEP)
      reply = client.with_context(BQI_CONTEXT) { client.call_rpc_global_array(BQI_RPC, parms) }
      taxonomy_ien_from(reply)
    end

    def save_site_parameters(client, division_ien, taxonomy_ien)
      param = "#{division_ien}|#{taxonomy_ien}|#{division_ien}|N"
      # A new site-parameter entry answers an error table after filing. The
      # read-back, not this reply, says whether the division was configured.
      client.with_context(RpmsRpc::Crs::CONTEXT) { client.call_rpc_global_array(SITE_RPC, param) }
      nil
    end

    def taxonomy_ien_from(raw)
      raise Error, "community taxonomy update returned no reply" if raw.nil?

      text = raw.to_s
      raise Error, "community taxonomy update reply is not a CIA blob" unless text.include?("\x00")

      nodes = text.split("\x00", 2).last.split("\x1e", -1)
      nodes.pop if nodes.last == ""
      row = nodes[1]
      raise Error, "community taxonomy update reply has no result row" if row.nil? || row.empty?

      result, _message, ctxien = row.split("^", 3)
      unless result == "1" && positive_ien?(ctxien)
        raise Error, "community taxonomy update failed (#{row})"
      end

      ctxien.to_i
    end

    def positive_ien?(value)
      case value
      when Integer then value.positive?
      when String then value.match?(/\A[1-9]\d*\z/)
      else false
      end
    end

    def same_ien?(left, right)
      positive_ien?(left) && positive_ien?(right) && left.to_s == right.to_s
    end

    def present?(value)
      !value.nil? && !value.to_s.strip.empty?
    end

    # Walks the patient-list section of a captured report. Page headers repeat
    # on every page; a list's description may wrap onto a second line; patients
    # are a line of identity followed by a line of denominator codes.
    class Parser
      M_ERROR_MARKERS = [ "MUMPS error", "%YDB-E-", "<UNDEFINED>" ].freeze
      PATIENT_LINE = /\A(?<name>.{24})(?<hrn>\d+)\s+\S+\s+[MFU]\s+\d+\s+(?<dob>\d{2}\/\d{2}\/\d{2})(?=\s|\z)/
      CODE = /\A[A-Z][A-Z0-9]*\z/
      ROLES = %i[numerator denominator exclusion].freeze

      def initialize(lines, measures, descriptions)
        @lines = lines
        @measures = measures
        @descriptions = descriptions
        @names = Array(measures).map(&:name).join(", ")
      end

      def call
        output_error!("report output is empty") if @lines.nil? || @lines.empty?
        output_error!("report output carries an M error") if m_error?

        section = patient_section
        content = strip_page_headers(section)
        require_descriptions!(content)
        walked = walk(content)
        assemble(walked)
      end

      private

      def output_error!(detail)
        raise OutputError, "#{@names}: #{detail}"
      end

      def m_error?
        @lines.any? { |line| M_ERROR_MARKERS.any? { |marker| line.to_s.include?(marker) } }
      end

      def patient_section
        index = @lines.index { |line| line.to_s.include?("All Patients") }
        output_error!("report output has no patient-list section") if index.nil?

        @lines[(index + 1)..] || []
      end

      def require_descriptions!(content)
        each_requested do |_ien, list_name, measure, description|
          count = occurrences(content, description)
          if count.zero?
            output_error!("#{measure.name} list #{list_name}: description not found in the patient-list section")
          elsif count > 1
            output_error!("#{measure.name} list #{list_name}: description appears more than once")
          end
        end
      end

      def each_requested
        @measures.each do |measure|
          ROLES.each do |role|
            measure.lists.fetch(role).each do |ien, list_name|
              text = @descriptions.fetch(ien) do
                output_error!("#{measure.name} list #{list_name}: no description for list #{ien}")
              end
              output_error!("#{measure.name} list #{list_name}: no description for list #{ien}") if text.nil? || normalize(text).empty?

              yield ien, list_name, measure, normalize(text), role
            end
          end
        end
      end

      def occurrences(lines, description)
        target = normalize(description)
        count = 0
        index = 0
        while index < lines.size
          if normalize(lines[index]) == target
            count += 1
            index += 1
          elsif wraps?(lines, index, target)
            count += 1
            index += 2
          else
            index += 1
          end
        end
        count
      end

      def wraps?(lines, index, target)
        return false if index + 1 >= lines.size
        return false if lines[index].strip.empty? || lines[index + 1].strip.empty?

        normalize("#{lines[index]} #{lines[index + 1]}") == target
      end

      def walk(lines)
        @current = nil
        @found = []
        index = 0
        while index < lines.size
          index = step(lines, index)
        end
        close_list
        @found
      end

      def step(lines, index)
        line = lines[index]
        if pending?
          return attach_evidence(line, index) if evidence_codes(line)

          output_error!("#{@current[:description]}: a patient line has no evidence line")
        end
        return index + 1 if blank?(line) || end_marker?(line) || dashes?(line) || measure_heading?(line)
        return skip_preamble(lines, index) if in_list? && legend?(line)

        span = description_span(lines, index)
        return open_list(lines, span) if span
        return mark_zero(index) if explicit_zero?(line)
        return open_patient(line, index) if patient_row(line)

        output_error!("#{list_label}cannot classify #{line.strip.inspect}")
      end

      def open_list(lines, span)
        close_list
        @current = { description: span[0], patients: [], saw_zero: false, pending: nil }
        skip_preamble(lines, span[1])
      end

      def mark_zero(index)
        output_error!("#{list_label}explicit zero outside a list") unless in_list?

        @current[:saw_zero] = true
        index + 1
      end

      def open_patient(line, index)
        output_error!("#{list_label}patient line outside a list") unless in_list?

        @current[:pending] = patient_row(line)
        index + 1
      end

      def attach_evidence(line, index)
        pending = @current[:pending]
        @current[:patients] << pending.merge(codes: evidence_codes(line))
        @current[:pending] = nil
        index + 1
      end

      def close_list
        return if @current.nil?

        description = @current[:description]
        if @current[:pending]
          output_error!("#{description}: a patient line has no evidence line")
        end
        if @current[:saw_zero] && @current[:patients].any?
          output_error!("#{description}: list reports zero patients and also lists patients")
        end
        if @current[:patients].empty? && !@current[:saw_zero]
          output_error!("#{description}: list has neither patients nor an explicit zero")
        end
        @found << @current
        @current = nil
      end

      def description_span(lines, index)
        return nil if lines[index].nil? || structural?(lines[index])

        1.upto(2) do |width|
          chunk = lines[index, width]
          next if chunk.nil? || chunk.size < width
          next if chunk.any? { |line| line.strip.empty? || structural?(line) }

          after = index + width
          after += 1 while after < lines.size && blank?(lines[after])
          return [ normalize(chunk.join(" ")), after ] if after < lines.size && legend?(lines[after])
        end
        nil
      end

      def skip_preamble(lines, index)
        saw_legend = false
        while index < lines.size
          line = lines[index]
          if blank?(line)
            index += 1
          elsif legend?(line)
            saw_legend = true
            index += 1
          elsif column_header?(line)
            index += 1
          elsif dashes?(line) && saw_legend
            return index + 1
          else
            break
          end
        end
        output_error!("#{list_label}list preamble is incomplete")
      end

      def strip_page_headers(lines)
        out = []
        index = 0
        while index < lines.size
          if header_start?(lines[index])
            index = consume_header(lines, index)
          else
            out << lines[index]
            index += 1
          end
        end
        out
      end

      def consume_header(lines, index)
        saw_patients = false
        cursor = index + 1
        while cursor < lines.size
          line = lines[cursor]
          # A further form feed is the next page. The banner under this one is
          # still this page's header, including the site line it carries.
          return cursor if line.to_s.include?("\f")
          if line.include?("All Patients")
            saw_patients = true
          elsif saw_patients && dashes?(line)
            return cursor + 1
          elsif !saw_patients && body_line?(line)
            return cursor
          end
          cursor += 1
        end
        cursor
      end

      def assemble(walked)
        grouped = {}
        walked.each { |list| (grouped[list[:description]] ||= []) << list }
        result = {}
        @measures.each do |measure|
          result[measure.name] = measure_result(measure, grouped)
        end
        result
      end

      def measure_result(measure, grouped)
        numerators = {}
        exclusions = {}
        denominator = []
        patients = {}
        ROLES.each do |role|
          measure.lists.fetch(role).each do |ien, list_name|
            description = normalize(@descriptions.fetch(ien))
            lists = grouped[description] || []
            output_error!("#{measure.name} list #{list_name}: description not found in the patient-list section") if lists.empty?
            output_error!("#{measure.name} list #{list_name}: description appears more than once") if lists.size > 1

            rows = lists.first[:patients]
            record_role(role, list_name, rows, measure, numerators, exclusions, denominator)
            rows.each { |row| add_patient(patients, row, measure) }
          end
        end
        {
          "numerator" => numerators,
          "denominator" => denominator.uniq.sort,
          "exclusion" => exclusions,
          "patients" => patients
        }
      end

      def record_role(role, list_name, rows, measure, numerators, exclusions, denominator)
        hrns = rows.map { |row| row[:hrn] }.uniq.sort
        case role
        when :numerator then numerators[list_name] = hrns
        when :exclusion then exclusions[list_name] = hrns
        when :denominator
          rows.each { |row| denominator << row[:hrn] if row[:codes].include?(measure.denominator_code) }
        end
      end

      def add_patient(patients, row, measure)
        existing = patients[row[:hrn]]
        if existing.nil?
          patients[row[:hrn]] = { "name" => row[:name], "denominators" => row[:codes].dup }
          return
        end
        if existing["name"] != row[:name]
          output_error!("#{measure.name}: patient #{row[:hrn]} is named #{existing["name"].inspect} and #{row[:name].inspect}")
        end
        row[:codes].each { |code| existing["denominators"] << code unless existing["denominators"].include?(code) }
      end

      def normalize(text)
        text.to_s.gsub(/\s+/, " ").strip
      end

      def pending? = in_list? && !@current[:pending].nil?

      def in_list? = !@current.nil?

      def list_label
        @current ? "#{@current[:description]}: " : ""
      end

      def blank?(line) = line.to_s.strip.empty?

      def dashes?(line) = line.to_s.strip.match?(/\A-{5,}\z/)

      def end_marker?(line) = line.to_s.strip.match?(/\AEND OF (SECTION \d+|REPORT)\z/)

      def explicit_zero?(line) = line.to_s.strip.match?(/\ATotal # of patients on list:\s+0\z/)

      def legend?(line)
        line.to_s.strip.start_with?("UP=User Pop", "AAD=", "CHD=")
      end

      def column_header?(line)
        line.to_s.strip.start_with?("PATIENT NAME", "DENOMINATOR")
      end

      def measure_heading?(line)
        text = normalize(line).sub(/\s*\(con't\)\z/, "")
        @measures.any? { |measure| text == measure.name }
      end

      def header_start?(line)
        text = line.to_s
        text.include?("\f") || text.include?("SENSITIVE INFORMATION")
      end

      def structural?(line)
        blank?(line) || dashes?(line) || end_marker?(line) || legend?(line) || column_header?(line) ||
          explicit_zero?(line) || measure_heading?(line) || header_start?(line) || patient_row(line)
      end

      def body_line?(line)
        explicit_zero?(line) || patient_row(line) || line.to_s.strip.start_with?("List of ")
      end

      def patient_row(line)
        match = PATIENT_LINE.match(line.to_s)
        return nil unless match

        month, day, = match[:dob].split("/").map(&:to_i)
        return nil unless (1..12).cover?(month) && (1..31).cover?(day)

        name = match[:name].strip
        return nil if name.empty?

        { name: name, hrn: match[:hrn] }
      end

      def evidence_codes(line)
        token, = line.to_s.strip.split(/\s+/, 2)
        return nil if token.nil? || token.empty?

        codes = token.split(",")
        return nil if codes.empty? || codes.any? { |code| !code.match?(CODE) }

        codes
      end
    end
    private_constant :Parser
  end
end
