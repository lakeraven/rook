# frozen_string_literal: true

module Rook
  module Crs
    module Definitions
      # Reads the taxonomy names and codes a clause's printed text names.
      #
      # Taxonomies are the names inside [ ] (the document's notation for "the
      # taxonomy where the associated codes reside"); a name must hold a letter, so
      # the comparison symbols [>] [<] [≥] are not taxonomies.
      #
      # Codes are recorded only after a printed code-system label from a closed list.
      # A code is a token holding a digit made of A-Z 0-9 . * - ; a following
      # `through` or `to` and a second code make a range; "(old code)" annotations are
      # skipped. A run of codes ends at the first token that is not a code, a comma,
      # `or`, `and`, `through`, `to` or "(old code)", or at a token that closes the
      # list (trailing ; or . or )), or where the next label begins. Codes not preceded
      # by a label are not recorded; the clause text keeps them verbatim.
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
          "Clinic codes?",
          "Provider codes?",
          'Behavioral Health System \(BHS\) problem codes?',
          "BHS problem codes?",
          "BHS POV or Problem Codes",
          "BHS POV"
        ].freeze
        LABEL = /\A\(?(?<label>#{LABELS.join('|')}):?(?=\s|\z)/
        # A code holds a digit and nothing but capitals, digits, ".", "*" and "-".
        CODE = /\A[A-Z0-9.*-]*[0-9][A-Z0-9.*-]*\z/
        BRACKETED = /\[([^\[\]]+)\]/
        # How many tokens a label can span; the longest has seven.
        LABEL_TOKENS = 8

        module_function

        def taxonomies(text)
          text.scan(BRACKETED).flatten.select { |name| name.match?(/[A-Za-z]/) }.uniq
        end

        def codes(text)
          tokens = text.split(" ")
          found = []
          index = 0
          while index < tokens.size
            label, used = label_at(tokens, index)
            if label
              index = run(tokens, index + used, label, found)
            else
              index += 1
            end
          end
          found
        end

        # [label as printed, tokens it spans] when a label starts at tokens[index].
        def label_at(tokens, index)
          match = LABEL.match(tokens[index, LABEL_TOKENS].join(" "))
          return nil unless match

          printed = match[:label]
          [ printed.gsub(/-\s+/, "-"), printed.split(" ").size ]
        end

        # Reads the code run starting at tokens[index]; returns the index of the token that ended it.
        def run(tokens, index, label, found)
          while index < tokens.size
            token = tokens[index]
            break if label_at(tokens, index)

            if token == "(old" && tokens[index + 1]&.match?(/\Acodes?\)[,;.]?\z/)
              closing = tokens[index + 1][-1]
              index += 2
              break if %w[; .].include?(closing)
            elsif %w[or and].include?(token)
              index += 1
            else
              code, closing, width = read_code(tokens, index)
              break unless code

              index += width
              through = nil
              if closing.nil? && %w[through to].include?(tokens[index])
                upper, upper_closing, upper_width = read_code(tokens, index + 1)
                if upper
                  through = upper
                  closing = upper_closing
                  index += 1 + upper_width
                end
              end
              found << { "label" => label, "code" => code, "through" => through }
              break if closing && closing != ","
            end
          end
          index
        end

        # [code, closing punctuation or nil, tokens used] for a code at tokens[index], else nil.
        # A code broken after a hyphen at a line end ("2335-" "8") is read as printed, joined.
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

          [ core, closing, width ]
        end
      end
    end
  end
end
