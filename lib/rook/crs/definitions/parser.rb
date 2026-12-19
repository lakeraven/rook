# frozen_string_literal: true

module Rook
  module Crs
    module Definitions
      # Parses the CRS 2026 (v26.0) National GPRA/GPRAMA Report definitions, as
      # rendered by `pdftotext -layout` and pinned by its provenance note, into
      # topic definitions (section 2) and the denominator populations (section 1.2).
      #
      # Every printed line of a topic lands in a clause or the parse fails: nothing
      # is dropped, nothing is invented. The layout it expects:
      #
      #   2.1       <group>                        group heading
      #   2.1.2     <topic title>                  topic heading (title may wrap)
      #   2.1.2.1   Owner and Contact              numbered subsections, each a heading
      #   ...       National Reporting, Denominators, Numerators, Definitions (or Definition),
      #             GPRA <year> Target (optional), Patient Lists
      #
      # and section 2 ends where the unnumbered "Acronyms" page begins.
      class Parser
        TOPIC_COUNT = 26
        OWNER_OMISSION = "[owner and contact omitted]"
        CHAPTER = "2.0"
        POPULATIONS_SECTION = "1.2"
        END_OF_TOPICS = "Acronyms"

        # The numbered subsections of a topic, by printed title.
        REQUIRED = {
          "Owner and Contact" => :owner,
          "National Reporting" => :national_reporting,
          "Denominators" => :denominators,
          "Numerators" => :numerators,
          "Definitions" => :definitions,
          "Patient Lists" => :patient_lists
        }.freeze
        ALTERNATE_TITLES = { "Definition" => "Definitions" }.freeze
        TARGET_TITLE = /\AGPRA \d{4} Target\z/

        # `footnotes` are the page footnotes printed while the subsection (or, before the first
        # subsection, the topic) was open.
        Subsection = Struct.new(:number, :title, :kind, :lines, :footnotes)
        Topic = Struct.new(:number, :title, :group, :preamble, :subsections, :footnotes)
        TOC_LEADERS = /\s*\.{4,}\s*\d+\z/
        TOC_ENTRY = /\A(?<number>\d+(?:\.\d+)+)\s+(?<title>\S.*)\z/

        def initialize(text, program:, release:, source:)
          @pages = PageText.pages(text)
          @lines = @pages.flat_map(&:items)
          @program = program
          @release = release
          @source = source
        end

        def parse
          topics = topics_from(topic_lines)
          unless topics.size == TOPIC_COUNT
            raise ExtractionError, "expected #{TOPIC_COUNT} measure topics in section 2, found #{topics.size}"
          end

          { "populations" => populations, "topics" => topics.map { |topic| topic_document(topic) } }
        end

        private

        def header(kind)
          {
            "schema_version" => Rook::Definitions::SCHEMA_VERSION,
            "kind" => kind,
            "program" => @program,
            "release" => @release
          }
        end

        # --- locating sections ------------------------------------------------

        def heading_index(number, from = 0)
          index = (from...@lines.size).find do |i|
            heading = @lines[i].heading
            heading && heading.number == number && !@lines[i].text.match?(/\.{4}/)
          end
          index or raise ExtractionError, "the rendering has no heading numbered #{number}"
        end

        # The lines of section 2: after its heading, up to the unnumbered "Acronyms" page.
        def topic_lines
          start = heading_index(CHAPTER)
          stop = (start + 1...@lines.size).find { |i| @lines[i].indent.zero? && @lines[i].stripped == END_OF_TOPICS }
          raise ExtractionError, "the rendering has no #{END_OF_TOPICS.inspect} page after section #{CHAPTER}" unless stop

          @lines[(start + 1)...stop]
        end

        # --- section 2 --------------------------------------------------------

        def topics_from(lines)
          topics = []
          group = nil
          topic = nil
          subsection = nil
          index = 0
          while index < lines.size
            line = lines[index]
            heading = line.heading
            if line.footnote?
              index += 1
              (subsection || topic or raise ExtractionError,
                                           "a footnote on pdf page #{line.pdf_page} is printed outside any topic").footnotes << line
            elsif heading
              title, index = wrapped_title(lines, index)
              verify_title(heading, title) if heading.depth <= 3
              case heading.depth
              when 2
                group = title
                topic = subsection = nil
              when 3
                raise ExtractionError, "topic #{heading.number} #{title} comes before any group heading" unless group

                topic = Topic.new(heading.number, title, group, [], [], [])
                subsection = nil
                topics << topic
              when 4
                subsection = open_subsection(topic, heading, title)
              else
                raise ExtractionError, "unexpected heading #{heading.number} #{title} in section 2"
              end
            else
              index += 1
              if subsection then subsection.lines << line
              elsif topic then topic.preamble << line
              elsif group
                raise ExtractionError, "text under group #{group} comes before its first topic (pdf page #{line.pdf_page})"
              end # text before the first group is the chapter's own introduction, not part of a topic
            end
          end
          topics
        end

        # [title, index of the next line]: a heading's title may wrap onto lines directly
        # below it at the same column.
        def wrapped_title(lines, index)
          heading = lines[index].heading
          title = [ heading.title ]
          index += 1
          return [ title.first, index ] unless heading.depth <= 3

          page = lines[index - 1].pdf_page
          while (line = lines[index]) && line.pdf_page == page && !line.gap && line.heading.nil? && line.indent == heading.column
            title << line.stripped
            index += 1
          end
          [ Clauses.normalize(title), index ]
        end

        # A group or topic title must be the one the document's table of contents prints: a line
        # under a heading at the heading's column is a wrapped title only if the contents say so.
        def verify_title(heading, title)
          expected = contents[heading.number]
          raise ExtractionError, "#{heading.number} #{title}: not in the table of contents" unless expected
          return if expected == title

          raise ExtractionError,
                "#{heading.number} #{title}: the title differs from the table of contents entry #{expected.inspect}"
        end

        # { number => title } of the table of contents: the entries (with dot leaders and a page
        # number) printed before section 2, a title that wraps joined with a space.
        def contents
          @contents ||= begin
            entries = {}
            pending = nil
            @lines[0...heading_index(CHAPTER)].each do |line|
              text = line.stripped
              entry = TOC_ENTRY.match(text)
              if entry && entry[:title].match?(TOC_LEADERS)
                entries[entry[:number]] = Clauses.normalize([ entry[:title].sub(TOC_LEADERS, "") ])
                pending = nil
              elsif entry
                pending = [ entry[:number], entry[:title] ]
              elsif pending && text.match?(TOC_LEADERS)
                entries[pending.first] = Clauses.normalize([ pending.last, text.sub(TOC_LEADERS, "") ])
                pending = nil
              else
                pending = nil
              end
            end
            entries
          end
        end

        def open_subsection(topic, heading, title)
          raise ExtractionError, "subsection #{heading.number} #{title} is outside any topic" unless topic
          unless heading.number.start_with?("#{topic.number}.")
            raise ExtractionError, "subsection #{heading.number} #{title} does not belong to topic #{topic.number} #{topic.title}"
          end

          subsection = Subsection.new(heading.number, title, kind_of(title, topic), [], [])
          topic.subsections << subsection
          subsection
        end

        def kind_of(title, topic)
          canonical = ALTERNATE_TITLES.fetch(title, title)
          return REQUIRED[canonical] if REQUIRED.key?(canonical)
          return :target if title.match?(TARGET_TITLE)

          raise ExtractionError, "#{topic.number} #{topic.title}: unrecognised subsection #{title.inspect}"
        end

        # --- one topic --------------------------------------------------------

        def topic_document(topic)
          subsections = index_subsections(topic)
          check_owner(topic, subsections.fetch(:owner))
          slug = Rook::Definitions.slug(topic.title)
          built = {}
          notes = preamble_notes(topic)
          topic.footnotes.each { |footnote| notes << footnote_note(footnote, topic.number) }
          topic.subsections.each do |subsection|
            next if subsection.kind == :owner

            built[subsection.kind], found = send("build_#{subsection.kind}", topic, subsection, slug)
            notes.concat(found)
            subsection.footnotes.each { |footnote| notes << footnote_note(footnote, subsection.number) }
          end
          header("topic").merge(
            "slug" => slug, "source" => @source, "section" => topic.number, "title" => topic.title,
            "group" => topic.group, "owner_program" => nil,
            "national_reporting" => built.fetch(:national_reporting),
            "denominators" => built.fetch(:denominators),
            "numerators" => built.fetch(:numerators),
            "definitions" => built.fetch(:definitions),
            "target" => built[:target],
            "patient_lists" => built.fetch(:patient_lists),
            "notes" => note_clauses(notes, slug)
          )
        end

        # Notes in the order printed: [first line, lines, section] each become `<slug>#note-N`.
        def note_clauses(notes, slug)
          notes.sort_by { |(line, _lines, _section)| [ line.pdf_page, line.row ] }.each_with_index.map do |(line, lines, section), i|
            Clauses.clause(id: "#{slug}#note-#{i + 1}", section: section, line: line, text: Clauses.normalize(lines), lines: lines)
          end
        end

        # Text printed under the topic heading before its first subsection must be Notes; its
        # section is the topic's own, no number is invented.
        def preamble_notes(topic)
          return [] if topic.preamble.empty?

          paragraphs = Clauses.note_paragraphs(topic.preamble)
          unless paragraphs
            line = topic.preamble.first
            raise ExtractionError,
                  "#{topic.number} #{topic.title}: text under the topic heading that is not a Note (pdf page #{line.pdf_page})"
          end

          paragraphs.map { |paragraph| [ paragraph.first, paragraph, topic.number ] }
        end

        # A page footnote is a note of the topic: its text verbatim with its number, on the page
        # where it is printed, in the section open there.
        def footnote_note(footnote, section) = [ footnote.first, footnote.lines, section ]

        # { kind => subsection }; fails naming "<section> <title>" and the missing subsection.
        def index_subsections(topic)
          by_kind = {}
          topic.subsections.each do |subsection|
            if by_kind.key?(subsection.kind)
              raise ExtractionError, "#{topic.number} #{topic.title}: subsection #{subsection.title} appears twice"
            end

            by_kind[subsection.kind] = subsection
          end
          REQUIRED.each do |title, kind|
            raise ExtractionError, "#{topic.number} #{topic.title}: missing required subsection #{title}" unless by_kind.key?(kind)
          end
          by_kind.each_value do |subsection|
            next unless subsection.lines.empty?

            raise ExtractionError, "#{topic.number} #{topic.title}: subsection #{subsection.number} #{subsection.title} is empty"
          end
          by_kind
        end

        # Every body line of Owner and Contact must be the omission marker; text is never echoed.
        def check_owner(topic, subsection)
          return if subsection.lines.all? { |line| line.stripped == OWNER_OMISSION }

          raise ExtractionError,
                "#{topic.number} #{topic.title}: subsection #{subsection.number} Owner and Contact holds text other than " \
                "#{OWNER_OMISSION}; the rendering must omit owners and contacts before it is extracted"
        end

        # Each build_<kind> returns [the subsection's clause(s), note entries].
        # A note entry is [first line, lines, section].

        def build_national_reporting(_topic, subsection, slug)
          [ Clauses.whole(subsection.lines, id: "#{slug}#national-reporting", section: subsection.number), [] ]
        end

        def build_denominators(topic, subsection, slug) = numbered_clauses(topic, subsection, slug, "denominator")

        def build_numerators(topic, subsection, slug) = numbered_clauses(topic, subsection, slug, "numerator")

        def numbered_clauses(topic, subsection, slug, name)
          where = "#{topic.number} #{topic.title}: #{subsection.number} #{subsection.title}"
          items, notes = Clauses.numbered(subsection.lines, where: where)
          raise ExtractionError, "#{where} has no numbered items" if items.empty?

          clauses = items.map do |item|
            marker, text = Clauses.marked(Clauses.normalize(item[:lines]))
            Clauses.clause(id: "#{slug}##{name}-#{item[:number]}", section: subsection.number, line: item[:line],
                           text: text, marker: marker, lines: item[:lines])
          end
          [ clauses, notes.map { |note| [ note[:line], note[:lines], subsection.number ] } ]
        end

        # Notes printed before the first definition title are notes; everything else is a definition.
        def build_definitions(topic, subsection, slug)
          where = "#{topic.number} #{topic.title}: #{subsection.number} #{subsection.title}"
          preamble, found = Clauses.definitions(subsection.lines, where: where)
          notes = preamble.empty? ? [] : Clauses.note_paragraphs(preamble)
          if found.empty? || notes.nil?
            raise ExtractionError,
                  "#{topic.number} #{topic.title}: #{subsection.number} #{subsection.title} holds text that is neither a definition nor a Note"
          end

          seen = Hash.new(0)
          clauses = found.map do |definition|
            base = Rook::Definitions.slug(definition[:lines].first.stripped)
            seen[base] += 1
            suffix = seen[base] > 1 ? "-#{seen[base]}" : ""
            Clauses.clause(id: "#{slug}#definition-#{base}#{suffix}", section: subsection.number, line: definition[:line],
                           text: Clauses.normalize(definition[:lines]), lines: definition[:lines])
          end
          [ clauses, notes.map { |paragraph| [ paragraph.first, paragraph, subsection.number ] } ]
        end

        # The target is everything printed before a paragraph that starts with "Note"; that
        # paragraph and what follows it is a note.
        def build_target(topic, subsection, slug)
          lines = subsection.lines
          note_at = lines.each_index.find { |i| i.positive? && lines[i].gap && lines[i].stripped.match?(Clauses::NOTE) }
          target = note_at ? lines[0...note_at] : lines
          notes = note_at ? [ [ lines[note_at], lines[note_at..], subsection.number ] ] : []
          [ Clauses.whole(target, id: "#{slug}#target", section: subsection.number), notes ]
        end

        # Patient list entries are bullets, or a single paragraph; Notes printed before them are notes.
        def build_patient_lists(topic, subsection, slug)
          lines = subsection.lines
          bullet = lines.index { |line| line.stripped.match?(Clauses::BULLET) }
          preamble = bullet ? lines.first(bullet) : []
          notes = preamble.empty? ? [] : Clauses.note_paragraphs(preamble)
          entries = notes && Clauses.list_entries(lines.drop(preamble.size))
          unless entries
            raise ExtractionError,
                  "#{topic.number} #{topic.title}: #{subsection.number} Patient Lists is not a Note followed by bullets, or one paragraph"
          end

          clauses = entries.each_with_index.map do |(line, entry_lines), i|
            Clauses.clause(id: "#{slug}#patient-list-#{i + 1}", section: subsection.number, line: line,
                           text: Clauses.normalize(entry_lines), lines: entry_lines)
          end
          [ clauses, notes.map { |paragraph| [ paragraph.first, paragraph, subsection.number ] } ]
        end

        # --- section 1.2 ------------------------------------------------------

        def populations
          start = heading_index(POPULATIONS_SECTION)
          stop = heading_index(CHAPTER, start + 1)
          title = @lines[start].heading.title
          lines = @lines[(start + 1)...stop]
          criteria = []
          sections = []
          section = nil
          counts = Hash.new(0)
          index = 0
          while index < lines.size
            line = lines[index]
            raise ExtractionError, "section 1.2 holds a footnote (pdf page #{line.pdf_page})" if line.footnote?

            if line.heading
              heading = line.heading
              index += 1
              unless heading.number.start_with?("#{POPULATIONS_SECTION}.")
                raise ExtractionError,
                      "section #{POPULATIONS_SECTION}: heading #{heading.number} #{heading.title} is not a subsection of " \
                      "#{POPULATIONS_SECTION} (pdf page #{line.pdf_page})"
              end
              section = heading.number
              sections << { "section" => section, "title" => heading.title, "page" => line.folio, "pdf_page" => line.pdf_page }
              next
            end

            index += 1
            if section.nil?
              raise ExtractionError, "section 1.2 text comes before its first subsection (pdf page #{line.pdf_page})"
            elsif (match = Clauses::BULLET.match(line.stripped))
              counts[section] += 1
              criteria << { section: section, id: "populations#criterion-#{section}-#{counts[section]}", line: line,
                            lines: [ line.with_text(match[:rest]) ] }
            elsif criteria.any? && criteria.last[:section] == section
              criteria.last[:lines] << line
            else
              raise ExtractionError, "section #{section} holds text that is not a bulleted criterion (pdf page #{line.pdf_page})"
            end
          end
          header("populations").merge(
            "source" => @source, "section" => POPULATIONS_SECTION, "title" => title, "sections" => sections,
            "criteria" => criteria.map do |c|
              Clauses.clause(id: c[:id], section: c[:section], line: c[:line], text: Clauses.normalize(c[:lines]), lines: c[:lines])
            end
          )
        end
      end
    end
  end
end
