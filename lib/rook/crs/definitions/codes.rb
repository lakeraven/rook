# frozen_string_literal: true

module Rook
  module Crs
    module Definitions
      # Reads the taxonomy names and codes a clause's printed text names.
      #
      # Taxonomies are the taxonomy names inside [ ] (the document's notation for "the
      # taxonomy where the associated codes reside"). The bracket's content, with a hyphen
      # that ended a printed line rejoined, splits on ", " and " and "; a part is a name when
      # it is capitals, digits and / . - and spaces, at least two words, so [ER], [ETDRS],
      # [PCC], [Problem List only], [F003] and the symbols [>] [<] [≥] are not names.
      #
      # Codes are recorded only in a code run, which starts after a printed code-system label
      # from a closed list and a code, and which:
      #
      #   - reads a code (a token holding a digit made of A-Z 0-9 . * -) wherever one may begin
      #     an entry: first, after a code, after a comma, or after "or" / "and" following one;
      #   - makes a code followed by `through` or `to` (also glued: through77049) and a second
      #     code a range, and a hyphenated code (200-202, I23.0-I23.6,
      #     F10.220-F10.29) a range too, whatever the side lengths, unless it has the LOINC shape
      #     (digits, a hyphen, one check digit: 17855-8), which is one code;
      #   - skips parenthesised text, "(old code)" annotations and a bare "old codes", which are
      #     never read as codes, and the description words printed after a code, so numbers inside
      #     a description are not codes either;
      #   - skips a bare number token that directly follows a code and is a footnote number
      #     printed on the same page: a footnote reference, not a code;
      #   - after a label that ends in "containing" (the patient education lists, which may start
      #     with "All"; the label is recorded from "Patient"), skips the printed strings and words
      #     before the first code, such as “TO-” or AOD-BNI, which hold no digit and are not codes;
      #   - ends at a bracket, a list bullet or dash, the next label, a closing ; or ., an unmatched ),
      #     or the end of a sentence or clause (. or :) in a description.
      #
      # Codes not in a run are not recorded; the clause text keeps them verbatim.
      module Codes
        # The code-system labels printed in the v26 definitions. "(s)" in the document is
        # printed as code or codes. A hyphen at a line end leaves "ICD- 10" in the joined text.
        LABELS = [
          'International Classification of Diseases \(ICD\)-\s?(?:9|10)',
          'Current Procedural Terminology \(CPT\)',
          'Logical Observations Identifiers, Names, Codes \(LOINC\) taxonomy',
          "LOINC taxonomy",
          '(?:POV|Procedure) ICD-\s?(?:9|10)',
          '(?:ICD)-\s?(?:9|10)',
          "CPT codes?",
          "CPT",
          'Immunization \(CVX\) codes?',
          "(?:RPMS )?Dental/ADA (?:CDT )?codes?",
          "(?:IHS )?Dental Tracking codes?",
          "(?:PCC )?Exam codes?",
          "Patient education codes? containing",
          "Clinic codes?",
          "Provider codes?",
          'Behavioral Health System \(BHS\) problem codes?',
          "BHS problem codes?",
          "BHS POV or Problem Codes",
          "BHS POV",
          "SNOMED(?: codes?)?"
        ].freeze
        # Labels match whatever the case; the label recorded is as printed.
        # A list of patient education codes may be introduced by "All"; the label is recorded from "Patient".
        LABEL = /\A\(?(?:All\s+(?=Patient education))?(?<label>#{LABELS.join('|')}):?(?=\s|\z)/i
        # A label that introduces a list "containing" strings and codes: the strings printed before
        # the first code (quoted prefixes such as “TO-”, which hold no digit) are not codes.
        CONTAINING = /containing\z/i
        # A code holds a digit and nothing but capitals, digits, ".", "*" and "-".
        CODE = /\A[A-Z0-9.*-]*[0-9][A-Z0-9.*-]*\z/
        BRACKETED = /\[([^\[\]]+)\]/
        TAXONOMY_NAME = %r{\A[A-Z][A-Z0-9/.\- ]*\z}
        # How many tokens a label can span; the longest has seven.
        LABEL_TOKENS = 8
        # "through77049": the word and the code printed without a space.
        GLUED_RANGE_WORD = /\A(through|to)([A-Z0-9.*-]*[0-9][A-Z0-9.*-]*[,;.)]*)\z/
        # A list bullet or dash: a new printed entry starts, so the run ends.
        BULLET = /\A[•–−]\z/
        # Digits, a hyphen and one check digit (17855-8): one code, not a range.
        LOINC_SHAPE = /\A\d+-\d\z/
        FOOTNOTE_NUMERAL = /\A\d{1,2}\z/

        module_function

        def taxonomies(text)
          text.scan(BRACKETED).flatten
              .flat_map { |inside| inside.gsub(/-\s+/, "-").split(/, | and /) }
              .map(&:strip)
              .select { |name| name.match?(TAXONOMY_NAME) && name.split(" ").size >= 2 }
              .uniq
        end

        # `footnotes` holds, for each space-separated word of `text`, the footnote numbers
        # printed on the page that word is printed on.
        def codes(text, footnotes: nil)
          scan(text, footnotes).first.map { |entry| entry.reject { |key, _| key == "at" } }
        end

        # The indexes, in `text.split(" ")`, of the words a code run reads as codes (the first word
        # of each code and of its range end is not counted twice: only where a code starts).
        def code_words(text, footnotes: nil)
          found, sources = scan(text, footnotes)
          found.map { |entry| sources[entry["at"]] }.uniq
        end

        # [entries with the token index they start at ("at"), the word index of every token].
        def scan(text, footnotes)
          tokens, pages, sources = tokenize(text, footnotes)
          found = []
          index = 0
          while index < tokens.size
            label, used = label_at(tokens, index)
            if label
              index = run_through_brackets(tokens, pages, index + used, label, found)
            elsif tokens[index].start_with?("[")
              index = past_bracket(tokens, index)
            else
              index += 1
            end
          end
          [ found, sources ]
        end

        # [words, footnote numbers of each word's page, index of the printed word each came from], with a glued "through77049" split in two
        # and a "[" glued to the end of a code ("B19.1*[BGP") split off it.
        def tokenize(text, footnotes)
          tokens = []
          pages = []
          sources = []
          text.split(" ").each_with_index do |token, index|
            glued = GLUED_RANGE_WORD.match(token)
            words = glued ? [ glued[1], glued[2] ] : [ token ]
            words = words.flat_map { |word| word.match?(/\A[^\[]+\[/) ? word.split(/(?=\[)/, 2) : [ word ] }
            words.each do |word|
              tokens << word
              pages << (footnotes ? footnotes[index] : [])
              sources << index
            end
          end
          [ tokens, pages, sources ]
        end

        # Reads a code run and, each time it ends at a taxonomy bracket, goes on past the bracket when
        # `and`, `or` or a comma follows it and then a code: the same run, the same label.
        def run_through_brackets(tokens, pages, index, label, found)
          loop do
            index, bracket = run(tokens, pages, index, label, found)
            return index unless bracket

            index = past_bracket(tokens, index)
            start = continuation(tokens, index)
            return index unless start

            index = start
          end
        end

        # The index of the code that continues a run after a bracket, else nil.
        def continuation(tokens, index)
          connector = tokens[index] == "," || %w[and or].include?(tokens[index])
          start = index
          start += 1 if connector && !tokens[index - 1].end_with?(",")
          return nil unless connector || tokens[index - 1].end_with?(",")

          start if start < tokens.size && read_code(tokens, start)
        end

        # The index after the bracket that opens at tokens[index].
        def past_bracket(tokens, index)
          depth = 0
          while index < tokens.size
            depth += tokens[index].count("[") - tokens[index].count("]")
            index += 1
            break unless depth.positive?
          end
          index
        end

        # [label as printed, tokens it spans] when a label starts at tokens[index].
        def label_at(tokens, index)
          match = LABEL.match(tokens[index, LABEL_TOKENS].join(" "))
          return nil unless match

          [ match[:label].gsub(/-\s+/, "-"), match[0].split(" ").size ]
        end

        # Reads the code run starting at tokens[index]; returns [the index of the token that ended it,
        # whether it ended at a taxonomy bracket].
        # `state` is :first (a code must come), :entry (a code may come) or :description (words
        # printed after a code, until a comma); `bare` is true right after a code with no comma.
        def run(tokens, pages, index, label, found)
          strings = label.match?(CONTAINING)
          state = :first
          bare = false
          depth = 0
          bracket = false
          while index < tokens.size
            token = tokens[index]
            if depth.zero?
              break if label_at(tokens, index) || token.match?(BULLET)

              if token.start_with?("[")
                bracket = true
                break
              end
            end

            if depth.positive? || token.start_with?("(")
              depth += token.count("(") - token.count(")")
              index += 1
              next if depth.positive?
              break if depth.negative?

              closing = token[/[,;.]\z/]
              break if closing && closing != ","

              state, bare = :entry, false if closing == "," && state != :first
              next
            end

            if connector?(tokens, index) && state != :description
              break if state == :first && !strings

              index += 1
              bare = false
              next
            end

            code, closing, width, upper = read_code(tokens, index)
            if code && state != :description
              if bare && closing.nil? && upper.nil? && code.match?(FOOTNOTE_NUMERAL) && pages[index].include?(code)
                index += 1 # a footnote reference after a code
                next
              end

              start = index
              index += width
              through = upper
              if through.nil? && closing.nil? && %w[through to].include?(tokens[index])
                end_code, end_closing, end_width, end_upper = read_code(tokens, index + 1)
                if end_code && end_upper.nil?
                  through = end_code
                  closing = end_closing
                  index += 1 + end_width
                end
              end
              found << { "label" => label, "code" => code, "through" => through, "at" => start }
              break if closing && closing != ","

              state = :entry
              bare = closing.nil?
              next
            end

            if state == :first && strings && !token.end_with?(".", ":") && token.count(")") <= token.count("(")
              index += 1 # a printed string before the first code of a "containing" list
              next
            end
            break if state == :first || token.count(")") > token.count("(")

            if token == "old" && tokens[index + 1]&.match?(/\Acodes?[,;.]?\z/)
              closing = tokens[index + 1][/[,;.]\z/]
              index += 2
              break if closing && closing != ","

              state = :entry
              bare = false
              next
            end

            break if token.end_with?(".", ":")

            index += 1
            bare = false
            state = token.match?(/[,;]\z/) ? :entry : :description
          end
          [ index, bracket ]
        end

        # "or", "and", or "with" directly followed by a code. ("with modifier 09950" is not: a
        # modifier is not a code of the label's system.)
        def connector?(tokens, index)
          return true if %w[or and].include?(tokens[index])

          tokens[index].downcase == "with" && !tokens[index + 1].nil? && !read_code(tokens, index + 1).nil?
        end

        # [code, closing punctuation or nil, tokens used, range end or nil] for a code at tokens[index],
        # else nil. A code broken after a hyphen at a line end ("2335-" "8") is read as printed,
        # joined. A hyphenated code whose two sides are codes is a range unless LOINC-shaped.
        def read_code(tokens, index)
          token = tokens[index].to_s
          following = tokens[index + 1]
          if token.end_with?("-") && following&.match?(/\A[A-Z0-9]/)
            token += following
            width = 2
          else
            width = 1
          end
          closing = token[/[,;.)]\z/]
          core = closing ? token[0...-1] : token
          return nil unless core.match?(CODE)

          lower, upper = hyphen_range(core)
          [ lower || core, closing, width, upper ]
        end

        # [lower, upper] when `code` is two codes joined by one hyphen, unless it has the LOINC shape.
        def hyphen_range(code)
          return nil if code.match?(LOINC_SHAPE)

          sides = code.split("-", -1)
          return nil unless sides.size == 2 && sides.all? { |side| side.match?(CODE) && !side.include?("-") }

          sides
        end
      end
    end
  end
end
