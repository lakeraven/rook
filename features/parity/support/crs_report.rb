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
    # denominator), and :exclusion. A Measure's name is CRS's indicator
    # heading, except where one CRS indicator carries a second scored list
    # with its own parity label (Good Glycemic Control; the 12-17 cohort
    # with its own denominator). That one is its own Measure with a
    # distinct name, queued under the same indicator.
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
    GOOD_GLYCEMIC_CONTROL = Measure.new(
      name: "Good Glycemic Control",
      indicator: 3,
      denominator_code: "UPDM",
      lists: {
        numerator: { 555 => "Good Glycemic Control" }.freeze,
        denominator: { 2 => "Documented A1c", 3 => "No Documented A1c" }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    BP_CONTROL = Measure.new(
      name: "Controlling High Blood Pressure - Million Hearts",
      indicator: 171,
      denominator_code: "HTN PT",
      lists: {
        numerator: { 364 => "Controlled BP (GPRA)" }.freeze,
        denominator: {
          364 => "Controlled BP (GPRA)",
          365 => "Not Controlled BP (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    DEPRESSION_SCREENING = Measure.new(
      name: "Depression Screening",
      indicator: 26,
      denominator_code: "UP",
      lists: {
        numerator: { 40 => "Documented Depression Screening (18+ UP) (GPRA)" }.freeze,
        denominator: {
          40 => "Documented Depression Screening (18+ UP) (GPRA)",
          41 => "No Documented Depression Screening (18+ UP) (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    DEPRESSION_SCREENING_12_17 = Measure.new(
      name: "Depression Screening 12-17",
      indicator: 26,
      denominator_code: "UP",
      lists: {
        numerator: { 238 => "Documented Depression Screening (12-17 UP) (GPRA)" }.freeze,
        denominator: {
          238 => "Documented Depression Screening (12-17 UP) (GPRA)",
          244 => "No Documented Depression Screening (12-17 UP) (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    # Dental lists on the CRS patient-list file (rook#150). Ien 18/19, 362/363
    # and 191/192 are the twin's own; every row's denominator column is UP.
    DENTAL_ACCESS = Measure.new(
      name: "Access to Dental Service",
      indicator: 9,
      denominator_code: "UP",
      lists: {
        numerator: { 18 => "Documented Dental Visit (GPRA)" }.freeze,
        denominator: {
          18 => "Documented Dental Visit (GPRA)",
          19 => "No Documented Dental Visit (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    DENTAL_SEALANTS = Measure.new(
      name: "Dental Sealants",
      indicator: 10,
      denominator_code: "UP",
      lists: {
        numerator: { 362 => "With intact dental sealants (GPRA)" }.freeze,
        denominator: {
          362 => "With intact dental sealants (GPRA)",
          363 => "No intact dental sealant (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    TOPICAL_FLUORIDE = Measure.new(
      name: "Topical Fluoride",
      indicator: 11,
      denominator_code: "UP",
      lists: {
        numerator: { 191 => "With topical fluoride application (GPRA)" }.freeze,
        denominator: {
          191 => "With topical fluoride application (GPRA)",
          192 => "No topical fluoride application (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    # Influenza lists on the CRS patient-list file (rook#257). Ien 419/420 and
    # 421/422 are the twin's own list-file rows; every row's denominator
    # column is UP. CRS prints "Influenza" for the 18+ list, the way
    # "Depression Screening" is the 18+ list.
    INFLUENZA = Measure.new(
      name: "Influenza",
      indicator: 12,
      denominator_code: "UP",
      lists: {
        numerator: { 421 => "Documented Influenza IZ 18+ (GPRAMA)" }.freeze,
        denominator: {
          421 => "Documented Influenza IZ 18+ (GPRAMA)",
          422 => "No Documented Influenza IZ 18+ (GPRAMA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    INFLUENZA_6MO_17 = Measure.new(
      name: "Influenza 6 months-17",
      indicator: 12,
      denominator_code: "UP",
      lists: {
        numerator: { 419 => "Documented Influenza IZ 6 mos - 17 yrs (GPRA)" }.freeze,
        denominator: {
          419 => "Documented Influenza IZ 6 mos - 17 yrs (GPRA)",
          420 => "No Documented Influenza IZ 6 mos - 17 yrs (GPRA)"
        }.freeze,
        exclusion: {}.freeze
      }.freeze
    )
    MEASURES = [
      GLYCEMIC_CONTROL, GOOD_GLYCEMIC_CONTROL, BP_CONTROL, DEPRESSION_SCREENING,
      DEPRESSION_SCREENING_12_17, DENTAL_ACCESS, DENTAL_SEALANTS, TOPICAL_FLUORIDE,
      INFLUENZA_6MO_17, INFLUENZA
    ].freeze

    # Denominator codes a measure's lists may print beyond the legend's. The
    # twin prints "UP,DV" (DV, the GPRA Dev "with dental visit"
    # sub-denominator) on the Sealants and Fluoride lists for a patient with a
    # dental visit. A code is accepted only on lists of the measure named
    # here; on any other list it is still an unknown denominator code.
    EXTRA_DENOMINATOR_CODES = {
      DENTAL_SEALANTS.name => %w[DV].freeze,
      TOPICAL_FLUORIDE.name => %w[DV].freeze
    }.freeze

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
          self.class.parse(lines, measures: measures, descriptions: descriptions, period: period)
        end
      rescue RpmsRpc::Error => e
        raise Error, "CRS report #{name}: #{e.message}"
      end
    end

    # The community taxonomy the operator division already uses, when
    # +community+ is one of its members, or a new one holding +community+
    # when the division has none. Returns { ien:, name: }.
    def ensure_site!(community:)
      raise Error, "community name is required" if community.nil? || community.to_s.strip.empty?

      # Set before any RPC. A later RpmsRpc::Error is wrapped once; a
      # CrsReport::Error raised below (a missing member, a bad read-back)
      # is already the harness error and must not be wrapped again.
      @site_write_sent = false
      begin
        @twin.as_operator do |client|
          division_ien = client.division.fetch(:ien)
          entry = site_entry(division_ien)
          if entry
            taxonomy = usable_taxonomy(entry)
            if taxonomy.nil?
              raise NotConfigured, "CRS site parameters for division #{division_ien} have no community taxonomy"
            end

            verified_member_taxonomy(taxonomy, community)
          else
            community_ien = community_ien!(community)
            taxonomy_ien = create_taxonomy(client, community_ien)
            save_site_parameters(client, division_ien, taxonomy_ien)
            read_back_taxonomy(division_ien, taxonomy_ien, community)
          end
        end
      rescue RpmsRpc::Error => e
        detail = "CRS site configuration failed: #{e.message}"
        detail = "#{detail}; the twin may hold a partial site configuration" if @site_write_sent
        raise Error, detail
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
    rescue RpmsRpc::Error => e
      raise Error, "health record number for patient #{dfn}: #{e.message}"
    end

    # Pure parser. descriptions: { list ien => description }. period, when
    # given, is the inclusive Range the patient-list "Report Period" lines
    # must all equal. The result is plain data a recorder can write.
    def self.parse(lines, measures:, descriptions:, period: nil)
      Parser.new(lines, measures, descriptions, period).call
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

      usable_taxonomy(entry)
    end

    # A site-parameter row whose community taxonomy is missing, unnamed, or
    # not a positive ien is unset. That is distinct from no row at all.
    def usable_taxonomy(entry)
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

    def read_back_taxonomy(division_ien, taxonomy_ien, community)
      entry = site_entry(division_ien)
      raise NotConfigured, "no CRS site parameters for division #{division_ien}" if entry.nil?

      tax = entry[:community_taxonomy]
      unless tax.is_a?(Hash) && same_ien?(tax[:ien], taxonomy_ien)
        found = tax.is_a?(Hash) ? tax[:ien].inspect : "none"
        raise Error, "CRS site parameters for division #{division_ien} point at taxonomy #{found}, not #{taxonomy_ien}"
      end

      name = tax[:name]
      raise Error, "CRS site parameters taxonomy #{taxonomy_ien} has no name" unless present?(name)

      verify_created_members!({ ien: tax[:ien], name: name }, community)
    end

    # The taxonomy just filed must read back as communities and name this one.
    # A listing on the wrong file, or without this community, is an error.
    # A taxonomy that cannot be read back is not verified.
    def verify_created_members!(taxonomy, community)
      name = taxonomy.fetch(:name)
      listing = taxonomy_members(name)
      file = listing[:file] if listing.is_a?(Hash)
      unless file == COMMUNITY_FILE
        raise Error, "taxonomy #{name} members are file #{file.inspect}, not #{COMMUNITY_FILE}"
      end
      return taxonomy if Array(listing[:members]).any? { |member| member[:low] == community }

      raise Error, "taxonomy #{name} does not include community #{community}"
    end

    def site_entry(division_ien)
      entries = RpmsRpc::Crs.site_parameters
      raise Error, "CRS site parameters returned no reply" if entries.nil?

      entries.find { |row| same_ien?(row.dig(:location, :ien), division_ien) }
    end

    def descriptions_for(measures)
      descriptions = {}
      measures.each do |measure|
        list_iens(measure).each do |ien|
          next if descriptions.key?(ien)

          descriptions[ien] = list_description(ien)
        end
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

    # One ien can be both the numerator and a denominator list. Queue and
    # read it once, numerator first, then denominator, then exclusion.
    def list_iens(measure)
      %i[numerator denominator exclusion].flat_map { |role| measure.lists.fetch(role).keys }.uniq
    end

    # Measures that share an indicator are one queued list: iens in measure
    # order, duplicates dropped. The same measure name twice is an error.
    def queue_lists(taxonomy, name, measures, period)
      lists = {}
      seen_names = {}
      measures.each do |measure|
        iens = list_iens(measure)
        raise ArgumentError, "#{measure.name} names no patient list" if iens.empty?
        raise ArgumentError, "#{measure.name} is given more than once" if seen_names[measure.name]

        seen_names[measure.name] = true
        prior = lists[measure.indicator]
        lists[measure.indicator] = prior ? (prior + iens).uniq : iens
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
      ien = queued[:report_ien] if queued.is_a?(Hash)
      return ien if ien.is_a?(Integer) && ien.positive?

      raise Error, "CRS report #{name}: no report ien"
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
      reply = client.with_context(BQI_CONTEXT) do
        @site_write_sent = true
        client.call_rpc_global_array(BQI_RPC, parms)
      end
      taxonomy_ien_from(reply)
    end

    def save_site_parameters(client, division_ien, taxonomy_ien)
      param = "#{division_ien}|#{taxonomy_ien}|#{division_ien}|N"
      # A new site-parameter entry answers an error table after filing. The
      # read-back, not this reply, says whether the division was configured.
      client.with_context(RpmsRpc::Crs::CONTEXT) do
        @site_write_sent = true
        client.call_rpc_global_array(SITE_RPC, param)
      end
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
    # on every page. A later measure's definition page has no "All Patients"
    # line; that page is skipped and is not a list, and it ends any open list.
    # A list opens on a description that starts at column 1 with "List of "
    # and may continue for any number of lines until the blank line before the
    # legend. Patients are a line of identity followed by a line of denominator
    # codes.
    class Parser
      M_ERROR_MARKERS = [ "MUMPS error", "%YDB-E-", "<UNDEFINED>" ].freeze
      # The name field is 24 columns: 23 of name, then at least one space,
      # then the HRN. A shifted HRN that starts inside that field does not
      # match. The community may contain spaces. DOB, the last medical visit,
      # and the last visit are fixed columns (string indexes 53, 62, and 72).
      # DOB is required. Either visit date may be blank; a date that is present
      # fills its eight-character column and is a calendar date.
      DOB_COLUMN = 53
      LAST_MEDICAL_COLUMN = 62
      LAST_VISIT_COLUMN = 72
      DATE_WIDTH = 8
      PATIENT_LINE = /\A
        (?<name>.{23})
        [ ]+
        (?<hrn>\d+)
        [ ]+
        (?<community>\S(?:.*\S)?)
        [ ]+
        (?<sex>[MFU])
        [ ]+
        (?<age>\d{1,3})
        [ ]+
        (?<dob>\d{2}\/\d{2}\/\d{2})
        [ 0-9\/]*
      \z/x
      # The denominator column is one whitespace-delimited token of
      # comma-joined letter codes, with no spaces and no empty pieces.
      DENOMINATOR_COLUMN = /\A[A-Z]+(,[A-Z]+)*\z/
      CODE = /\A[A-Z][A-Z0-9]*\z/
      LEGEND_CODES = %w[UP AC UPDM AD AAD PREG IMM CHD HR].freeze
      ROLES = %i[numerator denominator exclusion].freeze
      SENSITIVE_LINE = /\A\*{5}\s+SENSITIVE INFORMATION\s+\*{5}\z/
      SECTION_LINE = /Section \d+ of \d+, Page \d+\z/
      TITLE_LINE = /\A\*{3}\s+IHS \d{4} GPRA\/GPRAMA Patient List\s+\*{3}\z/
      VERSION_LINE = /\ACRS \d{4}, Version \S+\z/
      PERIOD_TEXT = "[A-Z][a-z]{2} \\d{2}, \\d{4}"
      REPORT_PERIOD_DATES = /Report Period:\s+(#{PERIOD_TEXT}) to (#{PERIOD_TEXT})/
      HEADER_REQUIRED = %i[sensitive section title site report_period all_patients].freeze
      # Definition and statistics pages sit between list pages. They carry the
      # banner through the baseline period and do not carry "All Patients".
      SUMMARY_HEADER = %i[sensitive section title site report_period previous baseline].freeze

      def initialize(lines, measures, descriptions, period)
        @lines = lines
        @measures = measures
        @descriptions = descriptions
        @period = period
        @names = Array(measures).map(&:name).join(", ")
        @report_ended = false
        # Indices in the header-stripped section whose line is the first line
        # after a page header. Recorded by strip_page_headers. A summary break
        # is a page break that follows a summary page: the open list ended there.
        @page_breaks = {}
        @summary_breaks = {}
        # Set while a summary body is skipped. Reported after the description
        # check: a description that appears only there is still not found.
        @summary_list_description = false
      end

      def call
        output_error!("report output is empty") if @lines.nil? || @lines.empty?
        output_error!("report output carries an M error") if m_error?

        section = patient_section
        check_report_period!(section)
        content = strip_page_headers(section)
        require_descriptions!(content)
        # A "List of " line in a summary is not an occurrence. Once every
        # requested description is present, that line is what the page holds.
        output_error!("summary page holds a list description") if @summary_list_description
        walked = walk(content)
        output_error!("patient-list section has no END OF REPORT") unless @report_ended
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

        start = index
        start -= 1 while start.positive? && !bare_form_feed?(@lines[start])
        @lines[start..] || []
      end

      # Every header line (stripped text starting with "Report Period:") must
      # carry the requested dates. Prose that merely mentions the Report Period
      # mid-line, as on the CRS 26.0 influenza definition page, is not a header.
      def check_report_period!(lines)
        return if @period.nil?

        dated = lines.select { |line| line.to_s.strip.start_with?("Report Period:") }
        output_error!("Report Period is not in the patient-list section") if dated.empty?

        dated.each do |line|
          match = line.match(REPORT_PERIOD_DATES)
          output_error!("Report Period does not match the requested period") unless match

          first = report_period_date(match[1])
          last = report_period_date(match[2])
          next if first == @period.begin && last == @period.end

          output_error!("Report Period does not match the requested period")
        end
      end

      # The shape check accepts any month-day-year text. A day that is not on
      # the calendar is an output error, not a Date::Error bubbling out.
      def report_period_date(text)
        date = Date.strptime(text, "%b %d, %Y")
        return date if date.strftime("%b %d, %Y") == text

        invalid_report_period!(text)
      rescue Date::Error
        invalid_report_period!(text)
      end

      def invalid_report_period!(text)
        raise OutputError, "#{@names}: Report Period #{text} is not a calendar date", cause: nil
      end

      def require_descriptions!(content)
        refuse_shared_descriptions!
        each_requested do |_ien, list_name, measure, description|
          count = occurrences(content, description)
          if count.zero?
            output_error!("#{measure.name} list #{list_name}: description not found in the patient-list section")
          elsif count > 1
            output_error!("#{measure.name} list #{list_name}: description appears more than once")
          end
        end
      end

      # A normalized description that belongs to more than one requested list
      # ien is shared. The same ien under two measures is one ien. Raised
      # here, before any list is read.
      def refuse_shared_descriptions!
        by_description = {}
        each_requested do |ien, list_name, _measure, description|
          by_ien = (by_description[description] ||= {})
          names = (by_ien[ien] ||= [])
          names << list_name unless names.include?(list_name)
        end
        shared = by_description.values.select { |by_ien| by_ien.size > 1 }
        return if shared.empty?

        detail = shared.map do |by_ien|
          by_ien.sort.map { |ien, names| "#{ien} (#{names.join(", ")})" }.join(" and ")
        end
        output_error!("description is shared by #{detail.sort.join("; ")}")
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

      # A matching N-line span is one occurrence. A repeated single line of the
      # same description, with no blank between the copies, is not one span: each
      # copy counts, so the duplicate is still "more than once". A reprint of the
      # open list directly after a stripped list-page header is the same
      # occurrence. A summary page ends the open list, so the same description
      # after it is another occurrence.
      def occurrences(lines, description)
        target = normalize(description)
        count = 0
        open_description = nil
        index = 0
        while index < lines.size
          open_description = nil if summary_break?(index)
          span = description_span(lines, index)
          if span && span[0] == target
            unless reprinted_list?(lines, index, span[0], open_description)
              count += 1
              open_description = target
            end
            index = span[1]
          elsif normalize(lines[index]) == target
            count += 1
            open_description = target
            index += 1
          elsif span
            open_description = span[0]
            index = span[1]
          else
            index += 1
          end
        end
        count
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
        # CRS never splits a list around a summary page. The open list ends
        # there, so a reprinted description on the next list page is a new one.
        close_list if summary_break?(index)
        line = lines[index]
        if @report_ended
          return index + 1 if blank?(line) || end_marker?(line)

          output_error!("content after END OF REPORT")
        end
        if pending?
          output_error!("#{@current[:description]}: a patient line has no evidence line") if patient_row(line)

          return attach_evidence(line, index) if evidence_codes(line)

          output_error!("#{@current[:description]}: a patient line has no evidence line")
        end
        if end_of_report?(line)
          @report_ended = true
          return index + 1
        end
        return index + 1 if blank?(line) || end_marker?(line) || dashes?(line) || measure_heading?(line)

        span = description_span(lines, index)
        return continue_list(lines, span) if span && reprinted_list?(lines, index, span[0], open_description)
        return open_list(lines, span) if span
        return mark_zero(index) if explicit_zero?(line)
        return open_patient(line, index) if patient_row(line)

        output_error!("#{list_label}cannot classify #{line.strip.inspect}")
      end

      def open_list(lines, span)
        close_list
        @current = {
          description: span[0],
          measure: measure_for(span[0]),
          patients: [],
          saw_zero: false,
          pending: nil
        }
        skip_preamble(lines, span[1])
      end

      # The list keeps its patients. The reprinted preamble supplies the column
      # again, including NUMERATOR.
      def continue_list(lines, span)
        skip_preamble(lines, span[1])
      end

      # While a list is open, CRS reprints that list's description at column 1
      # immediately after a list-page header (only blank lines may sit between).
      # A summary page has already closed that list.
      def reprinted_list?(lines, index, description, open_description)
        description == open_description && directly_after_page_header?(lines, index)
      end

      def directly_after_page_header?(lines, index)
        return true if @page_breaks[index]

        cursor = index
        while cursor.positive? && blank?(lines[cursor - 1])
          cursor -= 1
          return true if @page_breaks[cursor]
        end
        false
      end

      def open_description
        @current[:description] if in_list?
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

      # A list description starts at column 1 with "List of " and continues,
      # one non-blank non-structural line at a time, through the blank line
      # that precedes the legend. Any other width is not a list opening.
      def description_span(lines, index)
        return nil unless lines[index].to_s.start_with?("List of ")

        width = 0
        while index + width < lines.size
          current = lines[index + width]
          break if blank?(current) || structural?(current)

          width += 1
        end
        return nil unless width.positive?
        return nil if index + width >= lines.size || !blank?(lines[index + width])

        after = index + width
        after += 1 while after < lines.size && blank?(lines[after])
        return nil unless after < lines.size && legend?(lines[after])

        [ normalize(lines[index, width].join(" ")), after ]
      end

      def skip_preamble(lines, index)
        saw_legend = false
        saw_numerator = false
        while index < lines.size
          line = lines[index]
          if blank?(line)
            index += 1
          elsif legend?(line)
            saw_legend = true
            index += 1
          elsif column_header?(line)
            at = numerator_column_at(line)
            if at
              @current[:numerator_column] = at
              saw_numerator = true
            end
            index += 1
          elsif dashes?(line) && saw_legend
            output_error!("#{list_label}column header has no NUMERATOR") unless saw_numerator
            return index + 1
          else
            break
          end
        end
        output_error!("#{list_label}list preamble is incomplete")
      end

      # "NUMERATOR" on the DENOMINATOR header is where the free-text numerator
      # column starts. A denominator header that does not name it leaves the
      # column unknown, so the list fails closed.
      def numerator_column_at(line)
        text = line.to_s
        return nil unless text.strip.start_with?("DENOMINATOR")

        at = text.index("NUMERATOR")
        output_error!("#{list_label}column header has no NUMERATOR") if at.nil?

        at
      end

      def strip_page_headers(lines)
        out = []
        @page_breaks = {}
        @summary_breaks = {}
        index = 0
        follows_header = false
        summary_pending = false
        while index < lines.size
          line = lines[index]
          if glued_form_feed?(line)
            output_error!("page header has a form feed sharing a line with other text")
          elsif bare_form_feed?(line)
            index, summary = consume_header(lines, index)
            if summary
              index = skip_summary_body(lines, index)
              summary_pending = true
            end
            # A summary page ends an open list. The next line follows a page
            # header only when that next page is a list page.
            follows_header = !summary
          else
            @page_breaks[out.size] = true if follows_header
            @summary_breaks[out.size] = true if follows_header && summary_pending
            summary_pending = false
            follows_header = false
            out << line
            index += 1
          end
        end
        out
      end

      # A page header runs from its form feed through the dashed rule. Every
      # line in between is a known shape. The site line is the centered line
      # between the title or version and "Report Period:", not a fixed name.
      # Returns the index after the rule and whether the page is a summary.
      # A list page still requires HEADER_REQUIRED, including "All Patients".
      def consume_header(lines, index)
        seen = {}
        cursor = index + 1
        while cursor < lines.size
          line = lines[cursor]
          if glued_form_feed?(line) || bare_form_feed?(line)
            output_error!("page header ended before its dashed rule")
          elsif dashes?(line)
            return [ cursor + 1, true ] if summary_header?(seen)

            missing = HEADER_REQUIRED.reject { |kind| seen[kind] }
            output_error!("page header is missing #{missing.join(", ")}") unless missing.empty?

            return [ cursor + 1, false ]
          elsif blank?(line)
            cursor += 1
          else
            kind = header_kind(line, seen)
            output_error!("page header cannot accept #{line.strip.inspect}") if kind.nil?

            seen[kind] = true
            cursor += 1
          end
        end
        output_error!("page header has no dashed rule")
      end

      def summary_header?(seen)
        return false if seen[:all_patients]

        SUMMARY_HEADER.all? { |kind| seen[kind] }
      end

      # Free prose through the next page. A patient line, a list line, a page
      # banner, or an end marker on a summary page means a list was swallowed.
      # The form feed that starts the next page stays for the caller.
      def skip_summary_body(lines, index)
        while index < lines.size && !bare_form_feed?(lines[index])
          note_summary_line!(lines[index])
          index += 1
        end
        index
      end

      def summary_break?(index) = @summary_breaks[index]

      # A list description is recorded rather than raised here, so the
      # description check can still report a list that appears only in this
      # prose. Every other structural line fails closed immediately.
      def note_summary_line!(line)
        intrusion = summary_intrusion(line)
        if intrusion == "a list description"
          @summary_list_description = true
        elsif intrusion
          output_error!("summary page holds #{intrusion}")
        end
      end

      # A summary body is prose. These lines are list or page structure.
      def summary_intrusion(line)
        return "a form feed" if glued_form_feed?(line)
        return "a sensitive information banner" if header_start?(line)
        return "a patient line" if patient_row(line)
        return "a legend line" if legend?(line)
        return "a column header" if column_header?(line)
        return "an explicit zero" if explicit_zero?(line)
        return "a list total" if line.to_s.strip.start_with?("Total # of patients on list:")
        return "an end marker" if end_marker?(line)
        return "a list description" if line.to_s.start_with?("List of ")

        nil
      end

      def header_kind(line, seen)
        stripped = line.to_s.strip
        return :sensitive if !seen[:sensitive] && stripped.match?(SENSITIVE_LINE)
        return :section if seen[:sensitive] && !seen[:section] && stripped.match?(SECTION_LINE)
        return :title if seen[:section] && !seen[:title] && stripped.match?(TITLE_LINE)
        return :version if seen[:title] && !seen[:version] && !seen[:site] && stripped.match?(VERSION_LINE)
        return :site if seen[:title] && !seen[:site] && !seen[:report_period] && site_line?(line)
        return :report_period if seen[:site] && !seen[:report_period] && period_line?(stripped, "Report Period")
        return :previous if seen[:report_period] && !seen[:all_patients] && period_line?(stripped, "Previous Year Period")
        return :baseline if seen[:report_period] && !seen[:all_patients] && period_line?(stripped, "Baseline Period")
        return :all_patients if seen[:report_period] && !seen[:all_patients] && stripped == "All Patients"

        nil
      end

      def site_line?(line)
        text = line.to_s
        return false unless text.match?(/\A[ \t]+\S/)

        stripped = text.strip
        return false if stripped.empty? || stripped.include?("\f")
        return false if stripped.match?(SENSITIVE_LINE) || stripped.match?(SECTION_LINE)
        return false if stripped.match?(TITLE_LINE) || stripped.match?(VERSION_LINE)
        return false if period_line?(stripped, "Report Period")
        return false if period_line?(stripped, "Previous Year Period") || period_line?(stripped, "Baseline Period")
        return false if stripped == "All Patients" || dashes?(text) || patient_row(text)

        true
      end

      def period_line?(text, label)
        text.match?(/\A#{Regexp.escape(label)}:\s+#{PERIOD_TEXT} to #{PERIOD_TEXT}\z/)
      end

      def bare_form_feed?(line) = line.to_s.match?(/\A[ \t]*\f[ \t]*\z/)

      def glued_form_feed?(line)
        text = line.to_s
        text.include?("\f") && !bare_form_feed?(text)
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
        denominator_lists = []
        membership_rows = []
        patients = {}
        ROLES.each do |role|
          measure.lists.fetch(role).each do |ien, list_name|
            description = normalize(@descriptions.fetch(ien))
            lists = grouped[description] || []
            output_error!("#{measure.name} list #{list_name}: description not found in the patient-list section") if lists.empty?
            output_error!("#{measure.name} list #{list_name}: description appears more than once") if lists.size > 1

            rows = lists.first[:patients]
            assert_unique_hrns!(list_name, rows)
            denominator_lists << rows.map { |row| row[:hrn] } if role == :denominator
            membership_rows.concat(rows) if role == :numerator || role == :exclusion
            record_role(role, list_name, rows, measure, numerators, exclusions, denominator)
            rows.each { |row| add_patient(patients, row, measure) }
          end
        end
        assert_list_membership!(measure, denominator_lists, numerators, exclusions, denominator, membership_rows)
        {
          "numerator" => numerators,
          "denominator" => denominator.uniq.sort,
          "exclusion" => exclusions,
          "patients" => patients
        }
      end

      def assert_unique_hrns!(list_name, rows)
        seen = {}
        rows.each do |row|
          hrn = row[:hrn]
          output_error!("#{list_name}: HRN #{hrn} appears more than once in list") if seen[hrn]

          seen[hrn] = true
        end
      end

      def assert_list_membership!(measure, denominator_lists, numerators, exclusions, derived, membership_rows)
        counts = Hash.new(0)
        denominator_lists.each { |hrns| hrns.uniq.each { |hrn| counts[hrn] += 1 } }
        counts.each do |hrn, count|
          output_error!("HRN #{hrn} is on both denominator lists") if count > 1
        end
        covered = counts.keys
        (numerators.values + exclusions.values).flatten.each do |hrn|
          output_error!("HRN #{hrn} is not on any denominator list") unless covered.include?(hrn)
        end
        code = measure.denominator_code
        membership_rows.each do |row|
          next if derived.include?(row[:hrn]) && row[:codes].include?(code)

          output_error!("HRN #{row[:hrn]} is not in the denominator")
        end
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

      def blank?(line)
        text = line.to_s
        return false if text.include?("\f")

        text.strip.empty?
      end

      def end_of_report?(line) = line.to_s.strip == "END OF REPORT"

      def dashes?(line) = line.to_s.strip.match?(/\A-{5,}\z/)

      def end_marker?(line) = line.to_s.strip.match?(/\AEND OF (SECTION \d+|REPORT)\z/)

      def explicit_zero?(line) = line.to_s.strip.match?(/\ATotal # of patients on list:\s+0\z/)

      def legend?(line)
        line.to_s.strip.start_with?("UP=User Pop", "AAD=", "CHD=")
      end

      def column_header?(line)
        line.to_s.strip.start_with?("PATIENT NAME", "DENOMINATOR")
      end

      # A heading is CRS's indicator name, including a measure the caller did
      # not ask to score. That line is still a heading, not list content.
      def measure_heading?(line)
        text = normalize(line).sub(/\s*\(con't\)\z/, "")
        return false if text.empty?

        @measures.any? { |measure| text == measure.name } || MEASURES.any? { |measure| text == measure.name }
      end

      def header_start?(line)
        text = line.to_s
        text.include?("\f") || text.include?("SENSITIVE INFORMATION")
      end

      def structural?(line)
        blank?(line) || dashes?(line) || end_marker?(line) || legend?(line) || column_header?(line) ||
          explicit_zero?(line) || measure_heading?(line) || header_start?(line) || patient_row(line)
      end

      def patient_row(line)
        text = line.to_s
        match = PATIENT_LINE.match(text)
        return nil unless match
        return nil unless date_field(text, DOB_COLUMN) == match[:dob]
        return nil unless required_date?(match[:dob])
        return nil unless optional_date?(date_field(text, LAST_MEDICAL_COLUMN))
        return nil unless optional_date?(date_field(text, LAST_VISIT_COLUMN))
        return nil unless visit_columns_hold_the_tail?(text)

        name = match[:name].strip
        return nil if name.empty?

        { name: name, hrn: match[:hrn] }
      end

      def date_field(text, column)
        text[column, DATE_WIDTH].to_s
      end

      def required_date?(field)
        date_token?(field) && calendar_date?(field)
      end

      # A visit column is either all spaces or a calendar mm/dd/yy date filling
      # its 8 columns.
      def optional_date?(field)
        return calendar_date?(field) if date_token?(field)

        field == " " * DATE_WIDTH
      end

      def date_token?(field) = field.match?(/\A\d{2}\/\d{2}\/\d{2}\z/)

      # Characters after DOB are spaces, or they fall inside a visit column.
      def visit_columns_hold_the_tail?(text)
        text.each_char.with_index.all? { |char, index| tail_char?(char, index) }
      end

      def tail_char?(char, index)
        return true if index < DOB_COLUMN + DATE_WIDTH
        return true if char == " "
        return true if column_holds?(index, LAST_MEDICAL_COLUMN)
        return true if column_holds?(index, LAST_VISIT_COLUMN)

        false
      end

      def column_holds?(index, column)
        index >= column && index < column + DATE_WIDTH
      end

      def calendar_date?(text)
        Date.strptime(text, "%m/%d/%y")
        true
      rescue Date::Error
        false
      end

      def evidence_codes(line)
        stripped = denominator_text(line)
        return nil if stripped.empty?

        phrase = denominator_phrase(stripped)
        return phrase if phrase

        token, rest = stripped.split(/\s+/, 2)
        return nil if token.nil? || token.empty?

        if token.match?(DENOMINATOR_COLUMN)
          output_error!("malformed denominator codes") if comma_led_codes?(rest)
          return legend_codes(token)
        end
        output_error!("malformed denominator codes") if broken_denominator_column?(token, rest)
        return legend_codes(token) if token.match?(CODE) && !comma_led_codes?(rest)

        nil
      end

      # Commas in the numerator column are evidence text. Malformed-code
      # checks see only the characters before that column.
      def denominator_text(line)
        column = @current[:numerator_column]
        output_error!("#{list_label}column header has no NUMERATOR") if column.nil?

        line.to_s[0, column].strip
      end

      # Legend codes are single tokens. A measure may name a denominator
      # phrase that is not one of them. The phrase is the whole denominator
      # column, and only on a list that belongs to that measure.
      def denominator_phrase(text)
        code = list_measure&.denominator_code
        return nil if code.nil? || LEGEND_CODES.include?(code)
        return nil unless text == code

        [ code ]
      end

      def list_measure
        @current[:measure] if in_list?
      end

      # descriptions map a list ien to its text. The measures map that ien
      # to a measure. A list the caller did not ask to score is still in the
      # section; a known measure that owns the ien supplies its phrase.
      def measure_for(description)
        iens = iens_for(description)
        return nil if iens.empty?

        found = @measures.find { |measure| owns_ien?(measure, iens) }
        return found if found

        MEASURES.find { |measure| owns_ien?(measure, iens) }
      end

      def owns_ien?(measure, iens)
        iens.any? do |ien|
          ROLES.any? { |role| measure.lists.fetch(role).key?(ien) }
        end
      end

      def iens_for(description)
        iens_by_description[description] || []
      end

      def iens_by_description
        @iens_by_description ||= @descriptions.each_with_object({}) do |(ien, text), map|
          key = normalize(text.to_s)
          next if key.empty?

          (map[key] ||= []) << ien
        end
      end

      def legend_codes(token)
        codes = token.split(",")
        accepted = LEGEND_CODES + EXTRA_DENOMINATOR_CODES.fetch(list_measure&.name, [])
        unknown = codes.find { |code| !accepted.include?(code) }
        output_error!("unknown denominator code #{unknown}") if unknown

        codes
      end

      # A later piece that itself contains a comma is another code fragment
      # split off the denominator column by whitespace ("UPDM, AD, AAD").
      def comma_led_codes?(rest)
        rest.to_s.split(/\s+/).any? { |piece| piece.include?(",") }
      end

      def broken_denominator_column?(token, rest)
        blob = [ token, rest ].compact.join(" ")
        blob.include?(",") && blob.match?(/\A[A-Z, ]+\z/)
      end
    end
    private_constant :Parser
  end
end
