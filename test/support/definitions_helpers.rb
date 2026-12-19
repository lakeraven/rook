# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "psych"
require "rbconfig"
require "tmpdir"

# Shared spec helpers for the CRS v26.0 definitions as data (rook#232).
#
# Used by test/definitions/*_test.rb and features/definitions. Nothing here
# depends on Minitest or Cucumber: helpers return values or offense strings and
# the callers assert. The code under test (Rook::Definitions, bin/measure-definitions)
# and the json_schemer gem are loaded lazily, so a missing piece fails the
# tests that need it with a clear message instead of breaking the whole suite's load.
module DefinitionsSpec
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  DEFINITIONS_ROOT = File.join(REPO_ROOT, "definitions").freeze
  SCHEMA_REL = "schema/definition-1.json"
  SCHEMA_PATH = File.join(DEFINITIONS_ROOT, SCHEMA_REL).freeze
  PROGRAM = "ihs-crs"
  RELEASE = "26.0"
  PROGRAM_DIR = File.join(DEFINITIONS_ROOT, PROGRAM).freeze
  RELEASE_DIR = File.join(PROGRAM_DIR, RELEASE).freeze
  RELEASE_REL = "#{PROGRAM}/#{RELEASE}".freeze
  RELEASE_JSON_REL = "#{PROGRAM}/#{RELEASE}.json".freeze
  LOCK_REL = "#{PROGRAM}/#{RELEASE}.lock.json".freeze
  SOURCE_DIR = File.join(REPO_ROOT, "docs/measures/evidence/crs-v26/source").freeze
  RENDERING_NAME = "GPRAMeasuresV260.txt"
  RENDERING = File.join(SOURCE_DIR, RENDERING_NAME).freeze
  PROVENANCE = File.join(SOURCE_DIR, "PROVENANCE.md").freeze
  CLI = File.join(REPO_ROOT, "bin/measure-definitions").freeze
  PDF_HEADING = "## The published PDF (not committed)"
  TEXT_HEADING = "## The committed text rendering"
  SHA256_ROW = /^\|\s*sha256\s*\|\s*`([0-9a-f]{64})`\s*\|/
  OMISSION_MARKER = "[owner and contact omitted]"
  EXTRACTOR_TOOL = "rook measure-definitions"

  # The 26 measure topics of section 2: [section, title, group].
  TOPICS = [
    [ "2.1.1", "Diabetes Prevalence", "Diabetes Group" ],
    [ "2.1.2", "Diabetes: Glycemic Control", "Diabetes Group" ],
    [ "2.1.3", "Diabetes: Blood Pressure Control", "Diabetes Group" ],
    [ "2.1.4", "Statin Therapy to Reduce Cardiovascular Disease Risk in Patients with Diabetes", "Diabetes Group" ],
    [ "2.1.5", "Diabetes: Nephropathy Assessment", "Diabetes Group" ],
    [ "2.1.6", "Diabetic Retinopathy", "Diabetes Group" ],
    [ "2.2.1", "Access to Dental Services", "Dental Group" ],
    [ "2.2.2", "Dental Sealants", "Dental Group" ],
    [ "2.2.3", "Topical Fluoride", "Dental Group" ],
    [ "2.3.1", "Influenza", "Immunization Group" ],
    [ "2.3.2", "Adult Immunizations", "Immunization Group" ],
    [ "2.3.3", "Childhood Immunizations", "Immunization Group" ],
    [ "2.4.1", "Cervical Cancer Screening", "Cancer Screening Group" ],
    [ "2.4.2", "Cancer Screening: Mammogram Rates", "Cancer Screening Group" ],
    [ "2.4.3", "Colorectal Cancer Screening", "Cancer Screening Group" ],
    [ "2.4.4", "Tobacco Use and Exposure Assessment", "Cancer Screening Group" ],
    [ "2.4.5", "Tobacco Cessation", "Cancer Screening Group" ],
    [ "2.5.1", "Alcohol Screening", "Behavioral Health Group" ],
    [ "2.5.2", "Screening, Brief Intervention, and Referral to Treatment (SBIRT)", "Behavioral Health Group" ],
    [ "2.5.3", "Intimate Partner (Domestic) Violence Screening", "Behavioral Health Group" ],
    [ "2.5.4", "Depression Screening", "Behavioral Health Group" ],
    [ "2.6.1", "Childhood Weight Control", "Cardiovascular Disease Related Group" ],
    [ "2.6.2", "Controlling High Blood Pressure – Million Hearts", "Cardiovascular Disease Related Group" ],
    [ "2.6.3", "Statin Therapy for the Prevention and Treatment of Cardiovascular Disease",
      "Cardiovascular Disease Related Group" ],
    [ "2.7.1", "HIV Screening", "STD-Related Group" ],
    [ "2.8.1", "Breastfeeding Rates", "Other Clinical Group" ]
  ].map(&:freeze).freeze

  TOPIC_KEYS = %w[
    schema_version kind program release slug source section title group owner_program
    national_reporting denominators numerators definitions target patient_lists notes
  ].freeze
  CLAUSE_KEYS = %w[id section page pdf_page marker text taxonomies codes].freeze
  CODE_KEYS = %w[label code through].freeze
  SOURCE_KEYS = %w[file sha256 extractor].freeze
  EXTRACTOR_KEYS = %w[tool version].freeze
  POPULATIONS_KEYS = %w[schema_version kind program release source section title sections criteria].freeze
  POPULATION_SECTION_KEYS = %w[section title page pdf_page].freeze
  INDEX_KEYS = %w[schema_version kind program release source topics].freeze
  INDEX_ENTRY_KEYS = %w[slug file section title group markers].freeze
  # The lock of the files shared by every program and release (rook#232 amendment).
  SHARED_LOCK_REL = "definitions.lock.json"
  SHARED_LOCKED_RELS = [ "LICENSE", "README.md", "hrsa-uds/program.yaml", "ihs-crs/program.yaml", SCHEMA_REL ].sort.freeze
  RELEASE_JSON_KEYS = %w[schema_version kind program release source populations index topics].freeze
  MARKERS = [ "GPRA", "GPRAMA", "+", "§", nil ].freeze

  # Page chrome that must never reach clause text.
  CHROME = [
    "Performance Measure List and Definitions",
    "IHS Clinical Reporting System",
    "Version 26.0",
    "March 2026"
  ].freeze
  PAGE_HEADER = /\AIHS Clinical Reporting System\s+Version 26\.0\z/
  FOOTER_FIRST_LINE = "National GPRA/GPRAMA Report"
  HEADING = /\A\d+(?:\.\d+)+\s{2,}\S/
  # Any numbered heading printed at the left margin (one space or more after the number).
  NUMBERED_HEADING = /\A\d+(?:\.\d+)+\s+\S/
  # A page footnote starts with its number alone on a line printed left of the body
  # margin (columns 0-4); the footnote block runs from there to the page footer.
  FOOTNOTE_NUMBER = /\A {0,4}\d{1,2}\s*\z/
  # A taxonomy name as the design defines it: capitals, digits and / . - and spaces,
  # at least two space-separated words.
  TAXONOMY_NAME = %r{\A[A-Z][A-Z0-9/.\- ]*\z}
  # Text that ends section 2 (the back matter after the last topic).
  SECTION_TWO_END = /\AAcronyms\s*\z/

  module_function

  # --- lazy loading of the code under test --------------------------------

  # nil when Rook::Definitions loads, else a message saying what is missing.
  def api_load_problem
    return @api_load_problem if defined?(@api_load_problem)

    @api_load_problem = begin
      $LOAD_PATH.unshift(File.join(REPO_ROOT, "lib")) unless $LOAD_PATH.include?(File.join(REPO_ROOT, "lib"))
      require "rook"
      require "rook/definitions"
      missing = %w[Extract ExtractionError Lock SelfContainment EXTRACTOR_VERSION].reject do |name|
        Rook::Definitions.const_defined?(name, false)
      end
      missing.empty? ? nil : "Rook::Definitions is missing #{missing.join(', ')} (rook#232 not built yet)"
    rescue LoadError, NameError => e
      "rook/definitions could not be loaded (rook#232 not built yet): #{e.class}: #{e.message}"
    end
  end

  # nil when the json_schemer gem loads, else a message.
  def json_schemer_load_problem
    return @json_schemer_load_problem if defined?(@json_schemer_load_problem)

    @json_schemer_load_problem = begin
      require "json_schemer"
      nil
    rescue LoadError => e
      "the json_schemer gem could not be loaded (add it to the Gemfile's development/test group): #{e.message}"
    end
  end

  # --- naming --------------------------------------------------------------

  def slug(title)
    title.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
  end

  def topic_slugs = TOPICS.map { |_, title, _| slug(title) }

  def topic_rel(slug) = "#{RELEASE_REL}/#{slug}.yaml"

  # The FHIR R4 Measure projected from a topic (rook#236), relative to definitions/.
  def fhir_measure_rel(slug) = "#{RELEASE_REL}/fhir/#{slug}.json"

  # Every file the extractor writes, relative to `out`: the definitions and, since rook#236,
  # one FHIR Measure per topic.
  def generated_rels
    (topic_slugs.map { |s| topic_rel(s) } + topic_slugs.map { |s| fhir_measure_rel(s) } +
      [ "#{RELEASE_REL}/populations.yaml", "#{RELEASE_REL}/index.yaml", RELEASE_JSON_REL, LOCK_REL ]).sort
  end

  # --- files ---------------------------------------------------------------

  def files_under(root)
    return [] unless File.directory?(root)

    Dir.glob("**/*", File::FNM_DOTMATCH, base: root)
       .select { |rel| File.file?(File.join(root, rel)) }
       .sort
  end

  # Definition data files: every .yaml/.json under root except the schema, locks and the
  # FHIR Measure projections under <release>/fhir/ (rook#236), which are FHIR resources, not
  # definition-1 data.
  def data_rels(root)
    files_under(root).select { |rel| rel.end_with?(".yaml", ".json") }
                     .reject { |rel| rel == SCHEMA_REL || rel.end_with?(".lock.json") || rel.include?("/fhir/") }
  end

  def load_data(path)
    text = File.read(path, encoding: "UTF-8")
    path.end_with?(".json") ? JSON.parse(text) : Psych.safe_load(text)
  end

  def copy_definitions(tmp)
    target = File.join(tmp, "definitions")
    FileUtils.cp_r(DEFINITIONS_ROOT, target)
    target
  end

  def binary_offenses(root)
    files_under(root).filter_map do |rel|
      bytes = File.binread(File.join(root, rel))
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      if rel.downcase.end_with?(".pdf") || bytes.start_with?("%PDF")
        "#{rel}: is a PDF"
      elsif bytes.include?("\x00".b)
        "#{rel}: holds a NUL byte"
      elsif !text.valid_encoding?
        "#{rel}: is not valid UTF-8"
      end
    end
  end

  # --- clauses -------------------------------------------------------------

  def topic_clauses(topic)
    [ topic["national_reporting"], *Array(topic["denominators"]), *Array(topic["numerators"]),
      *Array(topic["definitions"]), topic["target"], *Array(topic["patient_lists"]),
      *Array(topic["notes"]) ].compact
  end

  # --- provenance ----------------------------------------------------------

  def provenance_sha256(heading, path = PROVENANCE)
    lines = File.read(path, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == heading } or raise "#{path} has no #{heading.inspect} heading"
    section = lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }.join
    match = section.match(SHA256_ROW) or raise "#{path} #{heading.inspect} has no sha256 row"
    match[1]
  end

  def pdf_sha256 = provenance_sha256(PDF_HEADING)
  def rendering_sha256 = provenance_sha256(TEXT_HEADING)

  def provenance_row(heading, field, path = PROVENANCE)
    lines = File.read(path, encoding: "UTF-8").lines
    start = lines.index { |line| line.strip == heading } or raise "#{path} has no #{heading.inspect} heading"
    section = lines[(start + 1)..].take_while { |line| !line.start_with?("## ") }
    row = section.find { |line| line.match?(/^\|\s*#{Regexp.escape(field)}\s*\|/) } or
      raise "#{path} #{heading.inspect} has no #{field} row"
    row.split("|")[2].strip
  end

  # A PROVENANCE.md copy whose rendering sha256 row reads `sha`.
  def provenance_with_rendering_sha(sha)
    text = File.read(PROVENANCE, encoding: "UTF-8")
    head, tail = text.split(TEXT_HEADING, 2)
    raise "PROVENANCE.md has no #{TEXT_HEADING.inspect} heading" unless tail

    replaced = tail.sub(SHA256_ROW) { |row| row.sub(/`[0-9a-f]{64}`/, "`#{sha}`") }
    raise "PROVENANCE.md rendering table has no sha256 row" if replaced == tail

    head + TEXT_HEADING + replaced
  end

  # --- the rendering -------------------------------------------------------

  def rendering_text = File.read(RENDERING, encoding: "UTF-8")

  # The 100 printed pages, split on form feeds (index 0 is pdf_page 1).
  def pages
    @pages ||= begin
      segments = rendering_text.split("\f", -1)
      segments.pop if segments.last.to_s.strip.empty?
      segments.freeze
    end
  end

  # The printed folio (last non-blank line) of a 1-based pdf page.
  def folio(pdf_page)
    pages.fetch(pdf_page - 1).lines.map(&:strip).reject(&:empty?).last
  end

  # The page's lines without its header line and footer block (footnotes included).
  def body_lines(pdf_page)
    lines = pages.fetch(pdf_page - 1).lines.map(&:chomp)
    header = lines.index { |line| line.strip.match?(PAGE_HEADER) }
    lines = lines[(header + 1)..] if header
    footer = lines.rindex { |line| line.strip == FOOTER_FIRST_LINE }
    footer ? lines[0...footer] : lines
  end

  # Whitespace normalisation only: strip each line, collapse runs of spaces,
  # join lines with one space.
  def normalize(text)
    text.to_s.split("\n").map { |line| line.strip.gsub(/[ \t]+/, " ") }.reject(&:empty?).join(" ")
  end

  # [body lines without the footnote block, footnote block lines] of a page.
  def split_footnotes(pdf_page)
    lines = body_lines(pdf_page)
    start = lines.index { |line| line.match?(FOOTNOTE_NUMBER) }
    start ? [ lines[0...start], lines[start..] ] : [ lines, [] ]
  end

  # The page's footnotes, each normalised with its leading number ("1 Validation study ...").
  def footnotes(pdf_page)
    split_footnotes(pdf_page).last.slice_before { |line| line.match?(FOOTNOTE_NUMBER) }
                             .map { |lines| normalize(lines.join("\n")) }
  end

  # Normalised page bodies with page chrome and footnote blocks removed.
  def normalized_bodies
    @normalized_bodies ||= (1..pages.size).map { |n| normalize(split_footnotes(n).first.join("\n")) }.freeze
  end

  # A note that holds one page footnote verbatim (its text starts with the footnote number).
  def footnote_note?(clause)
    clause["id"].to_s.include?("#note-") && clause["text"].to_s.match?(/\A\d{1,2} \S/)
  end

  # nil when the clause text is printed verbatim starting on its pdf_page, else why not.
  def trace_offense(clause)
    pdf_page = clause["pdf_page"]
    return "#{clause['id']}: pdf_page #{pdf_page.inspect} is not a page of the rendering" unless
      pdf_page.is_a?(Integer) && pdf_page.between?(1, pages.size)

    expected_folio = folio(pdf_page)
    return "#{clause['id']}: page #{clause['page'].inspect} is not the folio #{expected_folio} of pdf_page #{pdf_page}" unless
      clause["page"].to_s == expected_folio

    if footnote_note?(clause)
      return nil if footnotes(pdf_page).include?(normalize(clause["text"]))

      return "#{clause['id']}: text is not a footnote printed on pdf_page #{pdf_page}"
    end

    haystack = normalized_bodies[(pdf_page - 1)..].join(" ")
    needles = case clause["marker"]
    when "GPRA", "GPRAMA" then [ "#{clause['marker']}: #{normalize(clause['text'])}" ]
    when "+", "§" then [ "#{clause['marker']}#{normalize(clause['text'])}", "#{clause['marker']} #{normalize(clause['text'])}" ]
    else [ normalize(clause["text"]) ]
    end
    index = needles.filter_map { |needle| haystack.index(needle) }.min
    return "#{clause['id']}: text is not printed verbatim on or after pdf_page #{pdf_page}" unless index
    return "#{clause['id']}: text first appears after pdf_page #{pdf_page}" unless index <= normalized_bodies[pdf_page - 1].length

    nil
  end

  # The rendering without the 2.1.2.4 Numerators heading and its items.
  def rendering_without_numerators
    lines = rendering_text.lines
    start = lines.index { |line| line.match?(/\A2\.1\.2\.4\s+Numerators\s*\z/) } or
      raise "the rendering has no 2.1.2.4 Numerators heading"
    stop = ((start + 1)...lines.size).find { |i| lines[i].match?(HEADING) } or
      raise "no heading follows 2.1.2.4 Numerators"
    (lines[0...start] + lines[stop..]).join
  end

  # A rendering with one word changed (so its sha256 no longer matches).
  def rendering_tampered
    text = rendering_text
    changed = text.sub("Hemoglobin A1c documented during", "Hemoglobin A1c recorded during")
    raise "tamper target not found in the rendering" if changed == text

    changed
  end

  # `text` with `from` (which must occur exactly once) replaced by `to`.
  def tamper(text, from, to)
    count = text.scan(from).size
    raise "tamper target #{from.inspect} occurs #{count} times in the rendering, not once" unless count == 1

    text.sub(from) { to }
  end

  # Writes a tampered rendering plus a PROVENANCE.md copy that pins it (so the hash
  # check passes and the structure check decides); returns [rendering, provenance].
  def write_tampered_fixture(dir)
    rendering = File.join(dir, RENDERING_NAME)
    File.write(rendering, yield(rendering_text))
    provenance = File.join(dir, "PROVENANCE.md")
    File.write(provenance, provenance_with_rendering_sha(Digest::SHA256.file(rendering).hexdigest))
    [ rendering, provenance ]
  end

  # [printed page, pdf_page] of the line in the rendering that matches `pattern`.
  def line_location(pattern)
    pages.each_with_index do |page, index|
      next unless page.lines.any? { |line| line.chomp.match?(pattern) }

      return [ Integer(folio(index + 1)), index + 1 ]
    end
    raise "no line of the rendering matches #{pattern.inspect}"
  end

  # Writes rendering + provenance fixtures into dir; returns [rendering, provenance, expected_sha, actual_sha].
  def write_mismatched_fixture(dir)
    rendering = File.join(dir, RENDERING_NAME)
    File.write(rendering, rendering_tampered)
    [ rendering, PROVENANCE, rendering_sha256, Digest::SHA256.file(rendering).hexdigest ]
  end

  def write_numberless_fixture(dir)
    rendering = File.join(dir, RENDERING_NAME)
    File.write(rendering, rendering_without_numerators)
    provenance = File.join(dir, "PROVENANCE.md")
    File.write(provenance, provenance_with_rendering_sha(Digest::SHA256.file(rendering).hexdigest))
    [ rendering, provenance ]
  end

  # --- coverage --------------------------------------------------------------

  # Whitespace normalisation that also ignores bullets and dashes used as bullets.
  def coverage_normalize(text)
    text.to_s.gsub(/[•–−▪◦]/, " ").gsub(/\s+/, " ").strip
  end

  # [[pdf_page, line], ...] of every body line (chrome removed, footnotes kept).
  def body_line_sequence
    @body_line_sequence ||= (1..pages.size).flat_map { |n| body_lines(n).map { |line| [ n, line ] } }.freeze
  end

  # The body lines printed under a section-2 topic: from after its heading (and the
  # heading's wrapped title) up to the next topic heading or the end of section 2,
  # with numbered headings and the owner omission marker removed.
  def topic_body_lines(section)
    sequence = body_line_sequence
    sections = TOPICS.map(&:first)
    start = sequence.index { |_, line| line.match?(/\A#{Regexp.escape(section)}\s+\S/) } or
      raise "the rendering has no #{section} heading"
    following = sections[sections.index(section) + 1]
    stop = if following
      sequence.index { |_, line| line.match?(/\A#{Regexp.escape(following)}\s+\S/) }
    else
      sequence.index { |_, line| line.match?(SECTION_TWO_END) }
    end
    raise "no end found for topic #{section}" unless stop

    title = TOPICS.find { |s, _, _| s == section }[1]
    span = sequence[(start + 1)...stop]
    heading = sequence[start][1].sub(/\A\S+\s+/, "").strip
    while heading != title && span.any? && title.start_with?("#{heading} #{span.first[1].strip}")
      heading = "#{heading} #{span.shift[1].strip}"
    end
    span.reject { |_, line| line.strip.empty? || line.match?(NUMBERED_HEADING) || line.strip == OMISSION_MARKER }
  end

  # Body lines of the topic whose words (item number, GPRA/GPRAMA marker and bullets
  # ignored) are inside no clause of the topic.
  def coverage_offenses(topic)
    haystacks = topic_clauses(topic).map { |c| coverage_normalize(c["text"]) }
    topic_body_lines(topic["section"]).filter_map do |pdf_page, line|
      words = coverage_normalize(line.strip.sub(/\A\d+\.\s+/, "").sub(/\A(?:GPRAMA|GPRA):\s*/, "").sub(/\A[+§]\s*/, ""))
      next if words.empty? || haystacks.any? { |h| h.include?(words) }

      "#{topic['slug']}: pdf_page #{pdf_page}: #{words.inspect} is in no clause"
    end
  end

  # --- definition titles -------------------------------------------------------

  BULLET_LINE = /\A\s*[•–−▪◦]/
  # Margin lines that are not definition titles: notes and table captions.
  NOT_A_TITLE = /\A(?:Note:|Table \d)/

  def indent(line) = line[/\A */].size

  # [[pdf_page, line], ...] of every body line with the footnote block removed.
  def body_line_sequence_without_footnotes
    @body_line_sequence_without_footnotes ||=
      (1..pages.size).flat_map { |n| split_footnotes(n).first.map { |line| [ n, line ] } }.freeze
  end

  # The body column of each pdf_page: the least indent of a non-blank body line printed
  # right of the footnote/table columns (0-4). The rendering shifts some pages right.
  def page_body_columns
    @page_body_columns ||= body_line_sequence_without_footnotes
                           .reject { |_, line| line.strip.empty? || indent(line) < 5 }
                           .group_by(&:first)
                           .transform_values { |entries| entries.map { |_, line| indent(line) }.min }
                           .freeze
  end

  # The definition titles printed in a topic's Definitions subsection, in order: a
  # non-bullet line at the page's body column that does not continue a margin paragraph
  # and has deeper text (or a bullet) under it, across page breaks, footnotes excluded.
  # An independent scan of the rendering: no extractor code.
  def printed_definition_titles(section)
    sequence = body_line_sequence_without_footnotes
    start = sequence.index { |_, line| line.match?(/\A#{Regexp.escape(section)}\.\d+\s+Definitions?\s*\z/) } or
      raise "the rendering has no #{section} Definitions subsection"
    rest = sequence[(start + 1)..]
    stop = rest.index { |_, line| line.match?(NUMBERED_HEADING) || line.match?(SECTION_TWO_END) } || rest.size
    span = rest[0...stop].reject { |_, line| line.strip.empty? }
    margin = ->((pdf_page, line)) { indent(line) == page_body_columns[pdf_page] && !line.match?(BULLET_LINE) }
    span.each_with_index.filter_map do |entry, i|
      following = span[i + 1]
      next unless following && margin.call(entry)
      next if entry.last.strip.match?(NOT_A_TITLE)
      next if i.positive? && margin.call(span[i - 1])

      next_page, next_line = following
      next unless indent(next_line) > page_body_columns[next_page] || next_line.match?(BULLET_LINE)

      entry.last.strip
    end
  end

  # --- taxonomies -------------------------------------------------------------

  # The taxonomy names the design reads from a clause text: bracket contents with a
  # line-end hyphen rejoined, split on ", " and " and ", kept when the part is a
  # capitalised name of two or more words; in order, no duplicates.
  def expected_taxonomies(text)
    text.to_s.scan(/\[([^\[\]]*)\]/).flatten
        .flat_map { |inside| inside.gsub(/-\s+/, "-").split(/, | and /) }
        .map(&:strip)
        .select { |part| part.match?(TAXONOMY_NAME) && part.split(" ").size >= 2 }
        .uniq
  end

  # --- running the extractor -----------------------------------------------

  def extract(out, **options)
    Rook::Definitions::Extract.call(program: PROGRAM, release: RELEASE, out: out, **options)
  end

  def run_cli(*args)
    Open3.capture3(RbConfig.ruby, CLI, *args, chdir: REPO_ROOT)
  end

  # --- schema --------------------------------------------------------------

  # "<relative file>: <JSON pointer>: <message>" for every schema failure of
  # every data file under root.
  def schema_offenses(root, schema_path: File.join(root, SCHEMA_REL), only: nil)
    schemer = JSONSchemer.schema(JSON.parse(File.read(schema_path, encoding: "UTF-8")))
    rels = only || data_rels(root)
    rels.flat_map do |rel|
      data = load_data(File.join(root, rel))
      schemer.validate(data).map { |error| "#{rel}: #{error.fetch('data_pointer')}: #{error.fetch('error')}" }
    rescue Psych::Exception, JSON::ParserError => e
      [ "#{rel}: : does not parse (#{e.class}: #{e.message})" ]
    end
  end

  # --- YAML style ----------------------------------------------------------

  PLAIN_VALUE = /\A(?:-?\d+|null)\z/
  PLAIN_KEY = /\A[a-z_][a-z0-9_]*\z/

  def yaml_style_offenses(path, rel)
    text = File.read(path, encoding: "UTF-8")
    offenses = []
    offenses << "#{rel}: must end with exactly one newline" unless text.end_with?("\n") && !text.end_with?("\n\n")
    walk_yaml(Psych.parse_stream(text), rel, offenses, role: :value)
    offenses
  end

  def walk_yaml(node, rel, offenses, role:)
    where = "#{rel}:#{node.start_line + 1}"
    offenses << "#{where}: alias" if node.is_a?(Psych::Nodes::Alias)
    offenses << "#{where}: anchor #{node.anchor}" if node.respond_to?(:anchor) && node.anchor
    if node.respond_to?(:tag) && node.tag && !node.is_a?(Psych::Nodes::Document)
      offenses << "#{where}: tag #{node.tag}"
    end

    case node
    when Psych::Nodes::Scalar then scalar_style_offense(node, where, role, offenses)
    when Psych::Nodes::Sequence
      offenses << "#{where}: an empty list must be written []" if node.children.empty? &&
                                                                   node.style != Psych::Nodes::Sequence::FLOW
    end

    Array(node.children).each_with_index do |child, index|
      child_role = node.is_a?(Psych::Nodes::Mapping) && index.even? ? :key : :value
      walk_yaml(child, rel, offenses, role: child_role)
    end
  end

  def scalar_style_offense(node, where, role, offenses)
    return if node.style == Psych::Nodes::Scalar::DOUBLE_QUOTED

    if node.style == Psych::Nodes::Scalar::PLAIN
      allowed = role == :key ? PLAIN_KEY : PLAIN_VALUE
      return if node.value.match?(allowed)

      offenses << "#{where}: string #{node.value.inspect} must be double-quoted"
    else
      offenses << "#{where}: scalar #{node.value[0, 40].inspect} must be double-quoted, not block or single-quoted"
    end
  end
end
