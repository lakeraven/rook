# frozen_string_literal: true

require "cgi/escape"

module Rook
  module Crs
    # Text and HTML for a NationalGpraReport: banner, sources, period, one
    # row per measure, and the list of diabetic patients without a documented
    # A1c. Verification status is read from the parity table and fails closed.
    class ReportRenderer
      BANNER = "Synthetic data. CRS v25 logic for 5 measures, tested against scenarios written from the " \
               "CRS v25 specification. Not yet compared with an actual CRS run."
      MATCHES = "matches CRS on the synthetic parity population"
      NOT_VERIFIED = "not verified"
      NO_A1C_LIST = "diabetic patients without a documented A1c"
      NO_A1C_HEADING = "Diabetic patients without a documented A1c"
      NO_NAME = "(no name recorded)"

      def initialize(report, sources:, parity_table:)
        @report = report
        @sources = sources
        @parity = ParityTableCheck.new(parity_table)
      end

      def to_text
        lines = [ BANNER, "", "Sources" ]
        @sources.each { |source| lines << "#{source.id} #{source.platform}" }
        lines << ""
        lines << "Period: #{period_start} to #{period_end}"
        lines << ""
        @report.results.each { |result| lines << measure_line(result) }
        lines << ""
        lines.concat(patient_list_lines)
        lines.join("\n")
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
          "<p>#{h "Period: #{period_start} to #{period_end}"}</p>",
          measures_table_html,
          patient_list_html,
          "</body>",
          "</html>"
        ].join("\n")
      end

      # Fail closed. A measure reads MATCHES only when every condition holds.
      # nil, a String, an Array, missing keys, and wrong types all read
      # NOT_VERIFIED, and none of these checks raise.
      class ParityTableCheck
        EXPLAINED_CAUSES = %w[supplemental-fact intentional-modernization crs-bug].freeze

        def initialize(table)
          @table = table
        end

        def matches?(label)
          return false unless acceptable_table?

          row = sole_row(label)
          return false if row.nil?

          verified_cells?(row)
        end

        private

        # a. complete, with no incomplete reasons.
        # b. golden master from a real source. A fixture golden master is
        #    hand-written, not CRS output, so it never verifies.
        # c. at least one platform, and measures is an Array (the single
        #    matching row is checked per label).
        def acceptable_table?
          return false unless @table.is_a?(Hash)
          return false unless @table["complete"] == true

          reasons = @table["incomplete_reasons"]
          return false unless reasons.is_a?(Array) && reasons.empty?
          return false unless credible_golden_master?

          platforms = @table["platforms"]
          return false unless platforms.is_a?(Array) && !platforms.empty?

          @table["measures"].is_a?(Array)
        end

        def credible_golden_master?
          golden = @table["golden_master"]
          return false unless golden.is_a?(Hash)

          source = golden["source"]
          # A fixture golden master is hand-written, not CRS output, so it never verifies.
          source.is_a?(String) && !source.empty? && source != "fixture"
        end

        def sole_row(label)
          rows = @table["measures"].select { |row| row.is_a?(Hash) && row["measure"] == label }
          rows.one? ? rows.first : nil
        end

        # d. a Hash cell for every listed platform, each determined.
        # e. mismatches agree with mismatch_count, and each cause is explained.
        def verified_cells?(row)
          cells = row["cells"]
          return false unless cells.is_a?(Hash)

          @table["platforms"].all? { |platform| verified_cell?(cells[platform]) }
        end

        def verified_cell?(cell)
          return false unless cell.is_a?(Hash)
          return false unless cell["status"] == "determined"

          mismatches = cell["mismatches"]
          return false unless mismatches.is_a?(Array)
          return false unless mismatches.all? { |mismatch| explained?(mismatch) }
          return false unless cell["mismatch_count"].is_a?(Integer)

          # mismatch_count is the number of distinct parity ids. One patient
          # can mismatch in both populations, so the array may be longer than
          # the count; a count that matches the distinct ids agrees.
          mismatches.map { |mismatch| mismatch["parity_id"] }.uniq.size == cell["mismatch_count"]
        end

        def explained?(mismatch)
          mismatch.is_a?(Hash) && EXPLAINED_CAUSES.include?(mismatch["cause"])
        end
      end
      private_constant :ParityTableCheck

      private

      def measure_line(result)
        "#{result.measure.title} #{result.numerator} #{result.denominator} " \
          "#{rate_text(result)} #{status_text(result)}"
      end

      def rate_text(result)
        return "n/a" if result.denominator.zero?

        format("%.1f%%", result.rate_percent)
      end

      def status_text(result)
        @parity.matches?(@report.parity_label(result)) ? MATCHES : NOT_VERIFIED
      end

      def period_start
        @report.period.start_date.iso8601
      end

      def period_end
        @report.period.end_date.iso8601
      end

      def patient_list_lines
        lines = [ NO_A1C_HEADING ]
        patients = no_a1c_patients
        if patients.empty?
          lines << "The list is empty."
        else
          patients.each { |patient| lines << "#{patient.id} #{display_name(patient)}" }
        end
        lines
      end

      def no_a1c_patients
        @report.patient_list(NO_A1C_LIST)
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
        "<tr><td>#{h result.measure.title}</td><td>#{h result.numerator}</td>" \
          "<td>#{h result.denominator}</td><td>#{h rate_text(result)}</td>" \
          "<td>#{h status_text(result)}</td></tr>"
      end

      def patient_list_html
        heading = "<h2>#{h NO_A1C_HEADING}</h2>"
        patients = no_a1c_patients
        return "#{heading}\n<p>#{h "The list is empty."}</p>" if patients.empty?

        items = patients.map { |patient|
          "<li>#{h patient.id} #{h display_name(patient)}</li>"
        }.join("\n")
        "#{heading}\n<ul>\n#{items}\n</ul>"
      end

      def h(value)
        CGI.escapeHTML(value.to_s)
      end

      def css
        <<~CSS
          body { font-family: system-ui, sans-serif; margin: 2rem; line-height: 1.5; }
          table { border-collapse: collapse; width: 100%; }
          th, td { text-align: left; padding: .4rem .6rem; border-bottom: 1px solid #ccc; vertical-align: top; }
          .banner { max-width: 42rem; }
        CSS
      end
    end
  end
end
