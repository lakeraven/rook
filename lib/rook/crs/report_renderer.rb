# frozen_string_literal: true

require "cgi/escape"
require "rook/measure_result"
require "rook/provenance"
require "rook/source_coverage"

module Rook
  module Crs
    # Text and HTML for a NationalGpraReport: banner, sources, period, one
    # row per measure, and the list of diabetic patients without a documented
    # A1c. A report built through a site profile also names the profile version,
    # and a "Could not determine" section (the undetermined Encounter rows and
    # the held-out patient count) shows when there is a profile or a held-out
    # patient. Verification status is read from the parity table and fails
    # closed; it is NOT_VERIFIED for every measure while any patient is held out or any
    # undetermined Encounter row is listed. The section adds "Encounters not
    # attributable to a patient: N" when N is above zero. A line "Blood pressure
    # readings not placed on a known visit: N" shows when N is above zero and
    # Controlling High Blood Pressure is determined; it is left out while that
    # measure could not be determined (rook#158).
    # An incomplete report (CRS 26.0 §1.2.1: DEMO status unreadable for a
    # counted patient) also reads NOT_VERIFIED for every measure, whatever the
    # table says, and states each reason on an "Incomplete: " line (one line
    # saying no reason was given when the report gives none).
    #
    # A report built with a coverage (rook#158) adds a "Source coverage"
    # section after the measures: each data element and the ids of the loaded
    # sources supplying it, or none, then each source that failed to load. A
    # could-not-determine result's row names the elements no source supplies
    # and is always not verified; it never shows a count, a rate or n/a, and
    # the parity table is not read for it. When the no-A1c list cannot be
    # determined, its section says so instead of listing patients.
    class ReportRenderer
      BANNER = "Synthetic data. Targets CRS 26.0. Logic for 5 measures is encoded from the previous " \
               "CRS release's specification and not yet updated for 26.0. Compared with a CRS 26.0 recording on " \
               "the synthetic parity population only; see the parity table."
      MATCHES = "matches CRS on the synthetic parity population"
      NOT_VERIFIED = "not verified"
      # A measure verifies only against a complete table whose golden master
      # source is "crs".
      CRS_SOURCES = [ "crs" ].freeze
      NO_A1C_LIST = "diabetic patients without a documented A1c"
      NO_A1C_HEADING = "Diabetic patients without a documented A1c"
      NO_NAME = "(no name recorded)"
      INCOMPLETE_PREFIX = "Incomplete: "
      NO_REASON_GIVEN = "the report gave no reason"
      UNDETERMINED_HEADING = "Could not determine"
      NO_UNDETERMINED = "No undetermined encounters."
      NO_CODE = "(no code)"
      COULD_NOT_DETERMINE = "could not determine"
      COVERAGE_HEADING = "Source coverage"
      BLOOD_PRESSURE_LABEL = "Controlling High Blood Pressure"

      def initialize(report, sources:, parity_table:, provenance: nil)
        @report = report
        @sources = sources
        @parity = ParityTableCheck.new(parity_table, report: report, sources: sources)
        @provenance = provenance || default_provenance
      end

      def to_text
        lines = [ BANNER, "", "Sources" ]
        @sources.each { |source| lines << "#{plain(source.id)} #{plain(source.platform)}" }
        lines << ""
        lines << version_text if version
        lines << "Period: #{period_start} to #{period_end}"
        lines << ""
        unless incomplete_reasons.empty?
          incomplete_reasons.each { |reason| lines << plain(incomplete_text(reason)) }
          lines << ""
        end
        @report.results.each { |result| lines << measure_line(result) }
        lines << ""
        lines.concat(coverage_lines)
        lines.concat(undetermined_lines)
        lines.push(unplaced_bp_text, "") if unplaced_bp?
        lines.concat(patient_list_lines)
        finish_text(lines.join("\n"))
      end

      def to_html
        [
          "<!DOCTYPE html>",
          "<html lang=\"en\">",
          "<head>",
          "<meta charset=\"utf-8\">",
          "<title>#{h "CRS National GPRA Report"}</title>",
          "<style>#{css}</style>",
          "</head>",
          "<body>",
          "<p class=\"banner\">#{h BANNER}</p>",
          "<h1>#{h "CRS National GPRA Report"}</h1>",
          sources_html,
          version_html,
          "<p>#{h "Period: #{period_start} to #{period_end}"}</p>",
          *incomplete_html,
          measures_table_html,
          coverage_html,
          undetermined_html,
          unplaced_bp_html,
          patient_list_html,
          "<footer>",
          "<p class=\"provenance\">#{h @provenance}</p>",
          "</footer>",
          "</body>",
          "</html>"
        ].join("\n")
      end

      # Fail closed. MATCHES only when every condition below holds; otherwise
      # NOT_VERIFIED. A nil table, a String, an Array, missing keys, and wrong
      # types all read NOT_VERIFIED, and none of these checks raise.
      class ParityTableCheck
        def initialize(table, report:, sources:)
          @table = table
          @report = report
          @sources = sources
        end

        def matches?(result)
          return false unless result.determined?

          platform = shared_platform
          return false unless platform

          row = sole_row(@report.parity_label(result))
          return false unless row

          golden = integer_counts(row["golden"])
          counted = integer_counts(determined_cell(row, platform))
          return false unless golden && counted == golden && counted[1].positive?

          result.numerator == golden[0] && result.denominator == golden[1]
        end

        private

        def acceptable_table?
          return false unless @table.is_a?(Hash)
          return false unless @table["complete"] == true && @table["incomplete_reasons"] == []

          golden_master = @table["golden_master"]
          return false unless golden_master.is_a?(Hash) && CRS_SOURCES.include?(golden_master["source"])

          period = @table["period"]
          period.is_a?(Hash) &&
            period["start"] == @report.period.start_date.iso8601 &&
            period["end"] == @report.period.end_date.iso8601
        end

        def shared_platform
          return unless acceptable_table?
          return unless @sources.is_a?(Array) && !@sources.empty?

          names = @sources.map { |source| source.platform.to_s }.uniq
          return unless names.one?

          name = names.first
          platforms = @table["platforms"]
          name if platforms.is_a?(Array) && platforms.include?(name)
        end

        def sole_row(label)
          measures = @table["measures"]
          return unless measures.is_a?(Array)

          rows = measures.select { |row| row.is_a?(Hash) && row["measure"] == label }
          rows.first if rows.one?
        end

        def determined_cell(row, platform)
          cells = row["cells"]
          return unless cells.is_a?(Hash)

          cell = cells[platform]
          return unless cell.is_a?(Hash)
          return unless cell["status"] == "determined"
          return unless cell["mismatch_count"] == 0 && cell["mismatches"] == []

          cell
        end

        def integer_counts(entry)
          return unless entry.is_a?(Hash)

          numerator = entry["numerator"]
          denominator = entry["denominator"]
          return unless numerator.is_a?(Integer) && denominator.is_a?(Integer)

          [ numerator, denominator ]
        end
      end
      private_constant :ParityTableCheck

      private

      def default_provenance
        Rook::Provenance.new(source_ids: provenance_source_ids, data_set: nil)
      end

      # Only real source objects contribute an id. A non-array, or an entry
      # with no id, is skipped so a bad sources list cannot raise here.
      def provenance_source_ids
        return [] unless @sources.is_a?(Array)

        @sources.filter_map { |entry| entry.id if entry.respond_to?(:id) }
      end

      def finish_text(text)
        return "#{text}#{@provenance}" if text.end_with?("\n")

        "#{text}\n#{@provenance}"
      end

      def measure_line(result)
        return "#{plain(result.measure.title)} #{not_determined_text(result)} #{NOT_VERIFIED}" if result.could_not_determine?

        "#{plain(result.measure.title)} #{result.numerator} #{result.denominator} " \
          "#{rate_text(result)} #{status_text(result)}"
      end

      def not_determined_text(result)
        labels = result.missing_elements.map { |element| Rook::SourceCoverage::ELEMENTS.fetch(element) }
        "#{COULD_NOT_DETERMINE} (no source for #{labels.join(', ')})"
      end

      def rate_text(result)
        return "n/a" if result.denominator.zero?

        format("%.1f%%", result.rate_percent)
      end

      def status_text(result)
        return NOT_VERIFIED if result.could_not_determine? || unverifiable? || !report_complete?

        @parity.matches?(result) ? MATCHES : NOT_VERIFIED
      end

      def report_complete?
        @report_complete = @report.complete? == true unless defined?(@report_complete)
        @report_complete
      end

      # Each reason the report gives for being incomplete; none for a
      # complete report. An incomplete report that gives no reason still gets
      # one line saying so.
      def incomplete_reasons
        @incomplete_reasons ||=
          if report_complete?
            []
          else
            reasons = Array(@report.incomplete_reasons).map(&:to_s)
            reasons.empty? ? [ NO_REASON_GIVEN ] : reasons
          end
      end

      def incomplete_text(reason)
        "#{INCOMPLETE_PREFIX}#{reason}"
      end

      def incomplete_html
        incomplete_reasons.map { |reason| "<p class=\"incomplete\">#{h incomplete_text(reason)}</p>" }
      end

      def version
        @report.site_profile_version
      end

      # Any undetermined Encounter row or held-out patient: the counts are
      # not the whole population, so no measure verifies.
      def unverifiable?
        held_out? || unattributed? || !@report.undetermined_encounters.empty?
      end

      def unattributed?
        @report.unattributed_undetermined_encounters.positive?
      end

      def unattributed_html
        "\n<p>#{h unattributed_text}</p>" if unattributed?
      end

      def unplaced_bp?
        blood_pressure_determined? && @report.unresolved_bp_readings.positive?
      end

      def blood_pressure_determined?
        @report.results.none? do |result|
          result.could_not_determine? && @report.parity_label(result) == BLOOD_PRESSURE_LABEL
        end
      end

      def unplaced_bp_html
        "<p>#{h unplaced_bp_text}</p>" if unplaced_bp?
      end

      def unplaced_bp_text
        "Blood pressure readings not placed on a known visit: #{@report.unresolved_bp_readings}"
      end

      def held_out?
        !@report.undetermined_patients.empty?
      end

      def undetermined_section?
        !version.nil? || held_out? || unattributed?
      end

      def version_text
        "Site profile version: #{plain(version)}"
      end

      def version_html
        "<p>#{h "Site profile version: #{version}"}</p>" if version
      end

      def undetermined_row_text(row)
        "#{plain(row.code.nil? ? NO_CODE : row.code)} #{plain(row.reason)} #{plain(row.count)}"
      end

      def unattributed_text
        "Encounters not attributable to a patient: #{@report.unattributed_undetermined_encounters}"
      end

      def held_out_text
        "Patients held out of every measure: #{@report.undetermined_patients.size}"
      end

      def undetermined_lines
        return [] unless undetermined_section?

        rows = @report.undetermined_encounters
        lines = [ UNDETERMINED_HEADING ]
        lines.concat(rows.empty? ? [ NO_UNDETERMINED ] : rows.map { |row| undetermined_row_text(row) })
        lines << held_out_text
        lines << unattributed_text if unattributed?
        lines << ""
      end

      def undetermined_html
        return unless undetermined_section?

        rows = @report.undetermined_encounters
        body =
          if rows.empty?
            "<p>#{h NO_UNDETERMINED}</p>"
          else
            "<ul>\n#{rows.map { |row| "<li>#{h undetermined_row_text(row)}</li>" }.join("\n")}\n</ul>"
          end
        "<h2>#{h UNDETERMINED_HEADING}</h2>\n#{body}\n<p>#{h held_out_text}</p>#{unattributed_html}"
      end

      def period_start
        @report.period.start_date.iso8601
      end

      def period_end
        @report.period.end_date.iso8601
      end

      def coverage
        @report.coverage
      end

      def coverage_lines
        return [] if coverage.nil?

        [ COVERAGE_HEADING, *coverage.to_s.split("\n").map { |line| plain(line) }, "" ]
      end

      def coverage_html
        return if coverage.nil?

        rows = coverage.rows.map do |element, ids|
          "<tr><td>#{h Rook::SourceCoverage::ELEMENTS.fetch(element)}</td>" \
            "<td>#{h(ids.empty? ? 'none' : ids.join(', '))}</td></tr>"
        end
        failed = coverage.failed_sources.map do |descriptor|
          "<li>#{h "failed to load: #{descriptor.id} (supplies nothing)"}</li>"
        end
        html = "<h2>#{h COVERAGE_HEADING}</h2>\n<table>\n<thead>\n<tr><th>#{h "Data element"}</th>" \
               "<th>#{h "Supplied by"}</th></tr>\n</thead>\n<tbody>\n#{rows.join("\n")}\n</tbody>\n</table>"
        failed.empty? ? html : "#{html}\n<ul>\n#{failed.join("\n")}\n</ul>"
      end

      def patient_list_lines
        lines = [ NO_A1C_HEADING ]
        patients = no_a1c_patients
        if patients.is_a?(String)
          lines << plain(patients)
        elsif patients.empty?
          lines << "The list is empty."
        else
          patients.each { |patient| lines << "#{plain(patient.id)} #{plain(display_name(patient))}" }
        end
        lines
      end

      # The list's patients, or the reason (a String) the report cannot
      # determine the list.
      def no_a1c_patients
        @report.patient_list(NO_A1C_LIST)
      rescue Rook::MeasureResult::NotDeterminedError => error
        error.message
      end

      def display_name(patient)
        patient.name.nil? ? NO_NAME : patient.name
      end

      def sources_html
        items = @sources.map { |source| "<li>#{h source.id} #{h source.platform}</li>" }.join("\n")
        "<h2>#{h "Sources"}</h2>\n<ul>\n#{items}\n</ul>"
      end

      def measures_table_html
        rows = @report.results.map { |result| measure_row_html(result) }.join("\n")
        "<table>\n<thead>\n<tr><th>#{h "Measure"}</th><th>#{h "Numerator"}</th>" \
          "<th>#{h "Denominator"}</th><th>#{h "Rate"}</th><th>#{h "Status"}</th></tr>\n" \
          "</thead>\n<tbody>\n#{rows}\n</tbody>\n</table>"
      end

      def measure_row_html(result)
        if result.could_not_determine?
          return "<tr><td>#{h result.measure.title}</td><td colspan=\"3\">#{h not_determined_text(result)}</td>" \
                 "<td>#{h NOT_VERIFIED}</td></tr>"
        end

        "<tr><td>#{h result.measure.title}</td><td>#{h result.numerator}</td>" \
          "<td>#{h result.denominator}</td><td>#{h rate_text(result)}</td>" \
          "<td>#{h status_text(result)}</td></tr>"
      end

      def patient_list_html
        heading = "<h2>#{h NO_A1C_HEADING}</h2>"
        patients = no_a1c_patients
        return "#{heading}\n<p>#{h patients}</p>" if patients.is_a?(String)
        return "#{heading}\n<p>#{h "The list is empty."}</p>" if patients.empty?

        items = patients.map { |patient|
          "<li>#{h patient.id} #{h display_name(patient)}</li>"
        }.join("\n")
        "#{heading}\n<ul>\n#{items}\n</ul>"
      end

      def h(value)
        CGI.escapeHTML(plain(value))
      end

      # Data must not be able to insert lines into the text report.
      def plain(value)
        value.to_s.gsub(/[\p{C}\p{Zl}\p{Zp}]+/, " ")
      end

      def css
        <<~CSS
          body { font-family: system-ui, sans-serif; margin: 2rem; line-height: 1.5; }
          table { border-collapse: collapse; width: 100%; }
          th, td { text-align: left; padding: .4rem .6rem; border-bottom: 1px solid #ccc; vertical-align: top; }
          .banner { max-width: 42rem; }
          .incomplete { font-weight: bold; color: #8a1c00; border-left: 4px solid #8a1c00; padding-left: .6rem; }
        CSS
      end
    end
  end
end
