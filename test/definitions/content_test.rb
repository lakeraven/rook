# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# What the committed CRS v26.0 definitions say (rook#232): one file per
# section-2 topic, every clause traceable verbatim to its page, no page chrome.
class DefinitionsContentTest < Minitest::Test
  include DefinitionsTestHelpers

  SLUG = "diabetes-glycemic-control"

  def test_one_topic_file_per_section_two_topic
    expected = D.topic_slugs.map { |slug| "#{slug}.yaml" }
    on_disk = D.files_under(D::RELEASE_DIR).reject { |rel| %w[index.yaml populations.yaml source.yaml].include?(rel) || rel.start_with?("fhir/") }
    assert_equal 26, expected.size
    assert_equal expected.sort, on_disk.sort
    %w[diabetes-glycemic-control controlling-high-blood-pressure-million-hearts depression-screening].each do |slug|
      assert_includes D.topic_slugs, slug
    end
  end

  def test_each_topic_names_its_section_title_and_group
    D::TOPICS.each do |section, title, group|
      slug = D.slug(title)
      topic = committed_topic(slug)
      assert_equal D::TOPIC_KEYS, topic.keys, "#{slug}.yaml keys must be in the fixed order"
      assert_equal "1", topic["schema_version"]
      assert_equal "topic", topic["kind"]
      assert_equal D::PROGRAM, topic["program"]
      assert_equal D::RELEASE, topic["release"]
      assert_equal slug, topic["slug"]
      assert_equal section, topic["section"]
      assert_equal title, topic["title"]
      assert_equal group, topic["group"]
    end
  end

  def test_every_topic_cites_the_rendering_and_the_extractor
    require_definitions_api!
    expected = {
      "file" => D::RENDERING_NAME,
      "sha256" => D.rendering_sha256,
      "extractor" => { "tool" => D::EXTRACTOR_TOOL, "version" => Rook::Definitions::EXTRACTOR_VERSION }
    }
    committed_topics.each do |topic|
      assert_equal D::SOURCE_KEYS, topic["source"].keys, "#{topic['slug']} source keys"
      assert_equal D::EXTRACTOR_KEYS, topic["source"]["extractor"].keys, "#{topic['slug']} extractor keys"
      assert_equal expected, topic["source"], "#{topic['slug']} source"
    end
    assert_equal expected, committed_populations["source"]
    assert_equal expected, committed_index["source"]
  end

  def test_every_clause_has_the_fixed_keys_ids_and_sections
    committed_topics.each do |topic|
      slug = topic["slug"]
      clauses = D.topic_clauses(topic)
      ids = clauses.map { |c| c["id"] }
      assert_equal ids.uniq, ids, "#{slug}: clause ids must be unique"
      clauses.each do |c|
        assert_equal D::CLAUSE_KEYS, c.keys, "#{c['id']}: clause keys must be in the fixed order"
        assert c["id"].start_with?("#{slug}#"), "#{c['id']} must start with #{slug}#"
        if c["id"].include?("#note-") && c["section"] == topic["section"]
          # A note printed under the topic heading, before its first subsection.
        else
          assert_match(/\A#{Regexp.escape(topic['section'])}\.\d+\z/, c["section"], "#{c['id']} section")
        end
        refute c["section"].end_with?(".0"), "#{c['id']}: section #{c['section']} is invented, not printed"
        assert_kind_of Integer, c["page"], "#{c['id']} page"
        assert_kind_of Integer, c["pdf_page"], "#{c['id']} pdf_page"
        assert_includes D::MARKERS, c["marker"], "#{c['id']} marker"
        assert_kind_of String, c["text"]
        refute_empty c["text"], "#{c['id']} text"
        c["codes"].each { |code| assert_equal D::CODE_KEYS, code.keys, "#{c['id']} code keys" }
      end
      assert_equal "#{slug}#national-reporting", topic["national_reporting"]["id"]
      assert_equal "#{slug}#target", topic["target"]["id"] if topic["target"]
      topic["denominators"].each { |c| assert_match(/\A#{slug}#denominator-\d+\z/, c["id"]) }
      topic["numerators"].each { |c| assert_match(/\A#{slug}#numerator-\d+\z/, c["id"]) }
      topic["definitions"].each { |c| assert_match(/\A#{slug}#definition-[a-z0-9-]+\z/, c["id"]) }
      topic["patient_lists"].each_with_index { |c, i| assert_equal "#{slug}#patient-list-#{i + 1}", c["id"] }
      topic["notes"].each_with_index { |c, i| assert_equal "#{slug}#note-#{i + 1}", c["id"] }
      refute_empty topic["denominators"], "#{slug} denominators"
      refute_empty topic["numerators"], "#{slug} numerators"
      refute_empty topic["definitions"], "#{slug} definitions"
      refute_empty topic["patient_lists"], "#{slug} patient lists"
    end
  end

  def test_glycemic_numerator_two_traces_to_page_ten
    numerator = clause(glycemic["numerators"], "#{SLUG}#numerator-2")
    assert_equal({
                   "id" => "#{SLUG}#numerator-2",
                   "section" => "2.1.2.4",
                   "page" => 10,
                   "pdf_page" => 13,
                   "marker" => "GPRAMA",
                   "text" => "Poor control: A1c greater (>) than 9.",
                   "taxonomies" => [],
                   "codes" => []
                 }, numerator)
    assert_includes D.normalized_bodies[12], "2. GPRAMA: Poor control: A1c greater (>) than 9."
  end

  def test_glycemic_items_are_numbered_and_marked_as_printed
    topic = glycemic
    expected_ids = (1..4).map { |n| "#{SLUG}#numerator-#{n}" }
    assert_equal expected_ids, topic["numerators"].map { |c| c["id"] }
    assert_equal [ nil, "GPRAMA", nil, nil ], topic["numerators"].map { |c| c["marker"] }
    assert_equal "Hemoglobin A1c documented during the Report Period.", topic["numerators"][0]["text"]
    assert_equal "A1c is greater than or equal (≥) to 7 and less than (<) 8", topic["numerators"][2]["text"]

    denominator = clause(topic["denominators"], "#{SLUG}#denominator-1")
    assert_equal [ "2.1.2.3", 10, 13, "GPRAMA" ], denominator.values_at("section", "page", "pdf_page", "marker")
    assert_equal "User Pop Diabetic patients, defined as User Population patients diagnosed with diabetes prior " \
                 "to the Report Period, and at least two visits during the Report Period, and two DM-related " \
                 "visits ever or DM entry on the Problem List. The key denominator for this and all " \
                 "diabetes-related topics follows.", denominator["text"]

    reporting = topic["national_reporting"]
    assert_equal [ "2.1.2.2", 10, 13, nil ], reporting.values_at("section", "page", "pdf_page", "marker")
    assert_equal "NATIONAL (included in IHS Performance Report; reported to OMB and Congress)", reporting["text"]
    assert_empty topic["notes"]
  end

  def test_glycemic_definitions_carry_taxonomies_and_codes
    definitions = glycemic["definitions"]
    assert_equal [ "#{SLUG}#definition-diabetes", "#{SLUG}#definition-a1c" ], definitions.map { |c| c["id"] }
    definitions.each { |c| assert_equal "2.1.2.5", c["section"] }

    taxonomies = definitions.flat_map { |c| c["taxonomies"] }
    [ "SURVEILLANCE DIABETES", "BGP HGBA1C CPTS", "BGP HGBA1C LOINC CODES" ].each do |name|
      assert_includes taxonomies, name
    end

    diabetes = clause(definitions, "#{SLUG}#definition-diabetes")
    assert_equal [ 10, 13 ], diabetes.values_at("page", "pdf_page")
    assert_equal [ "SURVEILLANCE DIABETES" ], diabetes["taxonomies"]
    assert_equal [
      { "label" => "ICD-9", "code" => "250.00", "through" => "250.93" },
      { "label" => "ICD-10", "code" => "E10.*", "through" => "E13.*" }
    ], diabetes["codes"]

    a1c = clause(definitions, "#{SLUG}#definition-a1c")
    assert_equal [ 10, 13 ], a1c.values_at("page", "pdf_page")
    assert_equal [ "BGP HGBA1C CPTS", "BGP HGBA1C LOINC CODES" ], a1c["taxonomies"]
    cpt = "Current Procedural Terminology (CPT)"
    assert_includes a1c["codes"], { "label" => cpt, "code" => "83036", "through" => nil }
    assert_includes a1c["codes"], { "label" => cpt, "code" => "3044F", "through" => "3046F" }
    assert_operator a1c["codes"].index({ "label" => cpt, "code" => "83036", "through" => nil }), :<,
                    a1c["codes"].index({ "label" => cpt, "code" => "3044F", "through" => "3046F" }),
                    "codes are in order of appearance"
  end

  def test_glycemic_target_and_patient_lists
    topic = glycemic
    target = topic["target"]
    assert_equal [ "#{SLUG}#target", "2.1.2.6", 11, 14, nil ], target.values_at("id", "section", "page", "pdf_page", "marker")
    assert_equal "Poor Glycemic Control: During GPRA Year 2026, achieve the target rate of 12.1% for the " \
                 "proportion of patients with diagnosed diabetes who have poor glycemic control (defined as A1c " \
                 "greater than [>] 9).", target["text"]
    lists = topic["patient_lists"]
    assert_equal 6, lists.size
    assert_equal "List of diabetic patients with good glycemic control (Alc less than [<] 8).", lists[0]["text"]
    lists.each { |c| assert_equal [ "2.1.2.7", 11, 14 ], c.values_at("section", "page", "pdf_page") }
  end

  def test_every_clause_is_printed_verbatim_on_its_page
    offenses = committed_topics.flat_map { |topic| D.topic_clauses(topic) }
                               .concat(Array(committed_populations["criteria"]))
                               .filter_map { |c| D.trace_offense(c) }
    assert_empty offenses, "untraceable clauses:\n#{offenses.first(40).join("\n")}"
  end

  def test_no_clause_text_holds_page_chrome
    clauses = committed_topics.flat_map { |topic| D.topic_clauses(topic) } + Array(committed_populations["criteria"])
    refute_empty clauses
    clauses.each do |c|
      D::CHROME.each { |chrome| refute_includes c["text"], chrome, "#{c['id']} text holds page chrome" }
    end
  end

  def test_taxonomies_are_bracketed_names_in_order_without_duplicates
    clauses = committed_topics.flat_map { |topic| D.topic_clauses(topic) }
    clauses.each do |c|
      names = c["taxonomies"]
      assert_equal names.uniq, names, "#{c['id']} taxonomies repeat"
      assert_equal D.expected_taxonomies(c["text"]), names,
                   "#{c['id']}: taxonomies are the bracketed taxonomy names of its text, in order"
      names.each do |name|
        assert_match(/[A-Za-z]/, name, "#{c['id']}: #{name.inspect} is a bracketed symbol, not a taxonomy name")
        refute_equal "owner and contact omitted", name
      end
    end
  end

  def test_twenty_four_topics_have_a_target_and_each_matches_the_rendering
    topics = committed_topics
    with_target = topics.reject { |topic| topic["target"].nil? }
    assert_equal 24, with_target.size
    rendering = D.rendering_text
    topics.each do |topic|
      printed = rendering.match?(/^#{Regexp.escape(topic['section'])}\.\d+\s+GPRA 2026 Target\s*$/)
      assert_equal printed, !topic["target"].nil?, "#{topic['slug']}: target must be a clause exactly when printed"
      next unless topic["target"]

      assert_equal D::CLAUSE_KEYS, topic["target"].keys
    end
  end

  def test_owner_program_is_null_and_the_omission_marker_never_reaches_definitions
    committed_topics.each { |topic| assert_nil topic["owner_program"], "#{topic['slug']} owner_program" }
    D.files_under(D::DEFINITIONS_ROOT).each do |rel|
      refute_includes File.read(definitions_path(rel), encoding: "UTF-8"), D::OMISSION_MARKER, "definitions/#{rel}"
    end
  end

  def test_index_lists_every_topic_with_section_title_group_and_markers
    index = committed_index
    assert_equal D::INDEX_KEYS, index.keys
    assert_equal [ "1", "index", D::PROGRAM, D::RELEASE ], index.values_at("schema_version", "kind", "program", "release")
    entries = index["topics"]
    assert_equal 26, entries.size
    assert_equal D::TOPICS.map { |section, title, group| [ D.slug(title), "#{D.slug(title)}.yaml", section, title, group ] },
                 entries.map { |e| e.values_at("slug", "file", "section", "title", "group") }
    entries.each do |entry|
      assert_equal D::INDEX_ENTRY_KEYS, entry.keys
      topic = committed_topic(entry["slug"])
      expected = (topic["denominators"] + topic["numerators"]).filter_map { |c| c["marker"] }.uniq.sort
      assert_equal expected, entry["markers"], "#{entry['slug']} markers"
    end
    assert_equal [ "GPRAMA" ], entries.find { |e| e["slug"] == SLUG }["markers"]
  end

  def test_populations_hold_each_bulleted_criterion
    populations = committed_populations
    assert_equal D::POPULATIONS_KEYS, populations.keys
    assert_equal [ "1", "populations", D::PROGRAM, D::RELEASE, "1.2", "CRS Denominator Definitions" ],
                 populations.values_at("schema_version", "kind", "program", "release", "section", "title")
    criteria = populations["criteria"]
    counts = criteria.group_by { |c| c["section"] }.transform_values(&:size)
    assert_equal({ "1.2.1" => 2, "1.2.2.1" => 4, "1.2.2.2" => 4, "1.2.3.1" => 4, "1.2.3.2" => 4,
                   "1.2.4.1" => 4, "1.2.4.2" => 4 }, counts)
    criteria.group_by { |c| c["section"] }.each do |section, list|
      expected_ids = (1..list.size).map { |n| "populations#criterion-#{section}-#{n}" }
      assert_equal expected_ids, list.map { |c| c["id"] }
    end
    criteria.each { |c| assert_equal D::CLAUSE_KEYS, c.keys, "#{c['id']} keys" }

    refute criteria.any? { |c| c["section"].end_with?(".0") }, "no invented .0 section"

    beneficiary = clause(criteria, "populations#criterion-1.2.2.1-3")
    assert_equal [ "1.2.2.1", 6, nil ], beneficiary.values_at("section", "page", "marker")
    assert_equal "Must be American Indian/Alaska Native (AI/AN); defined as Beneficiary 01.", beneficiary["text"]
    assert_equal 8, clause(criteria, "populations#criterion-1.2.4.2-1")["page"]
  end

  POPULATION_SECTIONS = [
    [ "1.2.1", "For All Denominators" ],
    [ "1.2.2", "Active Clinical Population" ],
    [ "1.2.2.1", "National GPRA/GPRAMA Reporting" ],
    [ "1.2.2.2", "Local Reports" ],
    [ "1.2.3", "User Population" ],
    [ "1.2.3.1", "National GPRA/GPRAMA Reporting" ],
    [ "1.2.3.2", "Local Reports" ],
    [ "1.2.4", "Active Clinical Plus Behavioral Health (BH) Population" ],
    [ "1.2.4.1", "National GPRA/GPRAMA Reporting" ],
    [ "1.2.4.2", "Local Reports" ]
  ].freeze

  # Amendment: the printed population titles are kept, not only the criteria.
  def test_populations_keep_every_numbered_heading_with_its_title_and_page
    populations = committed_populations
    sections = populations["sections"]
    assert_kind_of Array, sections, "populations.yaml must have a sections list"
    sections.each { |entry| assert_equal D::POPULATION_SECTION_KEYS, entry.keys, "#{entry['section']} keys" }
    expected = POPULATION_SECTIONS.map do |section, title|
      page, pdf_page = D.line_location(/\A#{Regexp.escape(section)}\s+#{Regexp.escape(title)}\s*\z/)
      { "section" => section, "title" => title, "page" => page, "pdf_page" => pdf_page }
    end
    assert_equal expected, sections
    headings = sections.map { |entry| entry["section"] }
    populations["criteria"].each do |c|
      assert_includes headings, c["section"], "#{c['id']}: its section is one of the printed headings"
    end
  end

  def test_release_json_holds_the_same_release_as_the_yaml
    path = definitions_path(D::RELEASE_JSON_REL)
    assert File.file?(path), "definitions/#{D::RELEASE_JSON_REL} is not committed"
    text = File.read(path, encoding: "UTF-8")
    release = JSON.parse(text)
    assert_equal JSON.pretty_generate(release) + "\n", text, "26.0.json is JSON.pretty_generate plus one newline"
    assert_equal D::RELEASE_JSON_KEYS, release.keys
    assert_equal [ "1", "release", D::PROGRAM, D::RELEASE ], release.values_at("schema_version", "kind", "program", "release")
    assert_equal committed_populations["source"], release["source"]
    assert_equal committed_populations, release["populations"]
    assert_equal committed_index, release["index"]
    assert_equal committed_topics, release["topics"]
  end
end
