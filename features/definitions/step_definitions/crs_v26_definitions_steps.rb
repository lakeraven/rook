# frozen_string_literal: true

# Steps for features/definitions/crs_v26_definitions.feature (rook#232).
# Extraction runs into scratch directories; the committed definitions/ tree is
# only read. The code under test and json_schemer load lazily, so a missing
# piece fails these scenarios by name without breaking other features' load.

require "digest"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../../../test/support/definitions_helpers"

module DefinitionsWorld
  D = DefinitionsSpec
  CHECK = "definitions assertion failed"

  def defs_assert(condition, message)
    raise "#{CHECK}: #{message}" unless condition
  end

  def defs_require_api!
    problem = D.api_load_problem
    raise "#{CHECK}: #{problem}" if problem
  end

  def defs_require_json_schemer!
    problem = D.json_schemer_load_problem
    raise "#{CHECK}: #{problem}" if problem
  end

  def defs_tmpdir
    dir = Dir.mktmpdir("rook-definitions-feature-")
    (@defs_tmpdirs ||= []) << dir
    dir
  end

  def defs_extract
    defs_require_api!
    out = defs_tmpdir
    @defs_written = D.extract(out)
    out
  end

  def defs_load(root, rel)
    path = File.join(root, rel)
    defs_assert File.file?(path), "#{rel} is missing under #{root == D::DEFINITIONS_ROOT ? 'definitions/' : 'the extraction'}"
    D.load_data(path)
  end

  def defs_committed_root
    defs_assert File.directory?(D::DEFINITIONS_ROOT), "definitions/ is not committed"
    D::DEFINITIONS_ROOT
  end

  def defs_numerator(number)
    id = "#{@defs_topic['slug']}#numerator-#{number}"
    found = Array(@defs_topic["numerators"]).find { |c| c["id"] == id }
    defs_assert found, "no clause #{id}"
    found
  end

  def defs_nothing_written(out)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: out).none? { |p| ![ ".", ".." ].include?(File.basename(p)) }
  end
end

World(DefinitionsWorld)

Before("@definitions") do
  @defs_tmpdirs = []
end

After("@definitions") do
  Array(@defs_tmpdirs).each { |dir| FileUtils.rm_rf(dir) }
end

# --- extraction -------------------------------------------------------------

When("the extractor runs on the pinned v26 rendering") do
  @defs_out = defs_extract
end

When("the extractor runs for release 26.0") do
  @defs_out = defs_extract
end

When("the extractor runs twice") do
  @defs_runs = [ defs_extract, defs_extract ]
end

Then("there is one definition file per measure topic in section 2, {int} in all") do |count|
  dir = File.join(@defs_out, DefinitionsSpec::RELEASE_REL)
  topics = DefinitionsSpec.files_under(dir).select do |rel|
    rel.end_with?(".yaml") && DefinitionsSpec.load_data(File.join(dir, rel))["kind"] == "topic"
  end
  defs_assert topics.size == count, "expected #{count} topic files, found #{topics.size}"
  expected = DefinitionsSpec.topic_slugs.map { |slug| "#{slug}.yaml" }
  defs_assert topics.sort == expected.sort,
              "topic files differ from the section-2 topics: #{(topics - expected) | (expected - topics)}"
end

Then("each file validates against the schema") do
  defs_require_json_schemer!
  offenses = DefinitionsSpec.schema_offenses(@defs_out, schema_path: DefinitionsSpec::SCHEMA_PATH)
  defs_assert DefinitionsSpec.data_rels(@defs_out).size >= 29, "the extraction wrote too few data files"
  defs_assert offenses.empty?, "schema offenses:\n#{offenses.first(20).join("\n")}"
end

Then("the index lists each topic with its section, title and GPRA markers") do
  index = defs_load(@defs_out, "#{DefinitionsSpec::RELEASE_REL}/index.yaml")
  entries = Array(index["topics"])
  expected = DefinitionsSpec::TOPICS.map { |section, title, _group| [ DefinitionsSpec.slug(title), section, title ] }
  defs_assert entries.map { |e| e.values_at("slug", "section", "title") } == expected,
              "index topics differ from section 2"
  entries.each do |entry|
    topic = defs_load(@defs_out, DefinitionsSpec.topic_rel(entry["slug"]))
    markers = (topic["denominators"] + topic["numerators"]).filter_map { |c| c["marker"] }.uniq.sort
    defs_assert entry["markers"] == markers, "#{entry['slug']} index markers #{entry['markers'].inspect} != #{markers.inspect}"
  end
  glycemic = entries.find { |e| e["slug"] == "diabetes-glycemic-control" }
  defs_assert glycemic && glycemic["markers"] == [ "GPRAMA" ], "2.1.2 must be marked GPRAMA in the index"
end

Then("definitions\\/ihs-crs\\/26.0.json holds the same topics and clauses as the YAML files") do
  path = File.join(@defs_out, DefinitionsSpec::RELEASE_JSON_REL)
  defs_assert File.file?(path), "#{DefinitionsSpec::RELEASE_JSON_REL} was not written"
  release = JSON.parse(File.read(path, encoding: "UTF-8"))
  dir = DefinitionsSpec::RELEASE_REL
  topics = DefinitionsSpec.topic_slugs.map { |slug| defs_load(@defs_out, DefinitionsSpec.topic_rel(slug)) }
  defs_assert release["kind"] == "release", "26.0.json kind must be release"
  defs_assert release["topics"] == topics, "26.0.json topics differ from the topic YAML files"
  defs_assert release["populations"] == defs_load(@defs_out, "#{dir}/populations.yaml"), "populations differ"
  defs_assert release["index"] == defs_load(@defs_out, "#{dir}/index.yaml"), "index differs"
  @defs_json_rel = DefinitionsSpec::RELEASE_JSON_REL
end

Then("it validates against the schema") do
  defs_require_json_schemer!
  offenses = DefinitionsSpec.schema_offenses(@defs_out, schema_path: DefinitionsSpec::SCHEMA_PATH, only: [ @defs_json_rel ])
  defs_assert offenses.empty?, "26.0.json schema offenses:\n#{offenses.first(20).join("\n")}"
end

Then("both runs write identical files") do
  first, second = @defs_runs
  files = DefinitionsSpec.files_under(first)
  defs_assert !files.empty?, "the extractor wrote nothing"
  defs_assert files == DefinitionsSpec.files_under(second), "the two runs wrote different file lists"
  files.each do |rel|
    defs_assert File.binread(File.join(first, rel)) == File.binread(File.join(second, rel)), "#{rel} differs between runs"
  end
end

# --- a committed topic --------------------------------------------------------

Given("the v26 definition for {string}") do |title|
  root = defs_committed_root
  @defs_topic = defs_load(root, DefinitionsSpec.topic_rel(DefinitionsSpec.slug(title)))
  defs_assert @defs_topic["title"] == title, "the topic file's title is #{@defs_topic['title'].inspect}"
end

Then("numerator {int} has marker {string}, section {string}, page {int}") do |number, marker, section, page|
  @defs_clause = defs_numerator(number)
  actual = @defs_clause.values_at("marker", "section", "page")
  defs_assert actual == [ marker, section, page ], "numerator #{number} is #{actual.inspect}"
end

Then("its text is the verbatim numerator text from that page") do
  clause = @defs_clause
  defs_assert clause["text"] == "Poor control: A1c greater (>) than 9.", "numerator text is #{clause['text'].inspect}"
  defs_assert DefinitionsSpec.folio(clause["pdf_page"]) == clause["page"].to_s,
              "pdf_page #{clause['pdf_page']} does not carry printed page #{clause['page']}"
  body = DefinitionsSpec.normalized_bodies[clause["pdf_page"] - 1]
  defs_assert body.include?("#{clause['marker']}: #{clause['text']}"), "the text is not printed on its page"
  offense = DefinitionsSpec.trace_offense(clause)
  defs_assert offense.nil?, offense
end

Then("its definitions mention the taxonomies {string}, {string} and {string}") do |*names|
  taxonomies = Array(@defs_topic["definitions"]).flat_map { |c| c["taxonomies"] }
  names.each { |name| defs_assert taxonomies.include?(name), "no definition names the taxonomy #{name}" }
end

# --- schema -------------------------------------------------------------------

Given("a definition file whose numerator has no page") do
  defs_committed_root
  @defs_root = DefinitionsSpec.copy_definitions(defs_tmpdir)
  @defs_broken_rel = DefinitionsSpec.topic_rel("diabetes-glycemic-control")
  path = File.join(@defs_root, @defs_broken_rel)
  topic = DefinitionsSpec.load_data(path)
  topic["numerators"][1].delete("page")
  File.write(path, JSON.pretty_generate(topic) + "\n") # JSON is YAML
end

When("the schema test runs") do
  defs_require_json_schemer!
  @defs_offenses = DefinitionsSpec.schema_offenses(@defs_root)
end

Then("it fails naming the file and the missing field") do
  offenses = @defs_offenses
  defs_assert !offenses.empty?, "the schema test passed a numerator without page"
  defs_assert offenses.any? { |o| o.start_with?("#{@defs_broken_rel}: ") && o.include?("page") },
              "no offense names #{@defs_broken_rel} and page:\n#{offenses.join("\n")}"
end

# --- self-containment and lock ------------------------------------------------

When("the self-containment test runs") do
  defs_require_api!
  @defs_offenses = Rook::Definitions::SelfContainment.offenses(defs_committed_root)
end

Then("no file under definitions\\/ refers to a path outside definitions\\/") do
  defs_assert @defs_offenses.empty?, "self-containment offenses:\n#{@defs_offenses.join("\n")}"
end

Then("definitions\\/ has a README and a LICENSE") do
  readme = File.join(DefinitionsSpec::DEFINITIONS_ROOT, "README.md")
  license = File.join(DefinitionsSpec::DEFINITIONS_ROOT, "LICENSE")
  defs_assert File.file?(readme), "definitions/README.md is missing"
  defs_assert File.file?(license), "definitions/LICENSE is missing"
  head = File.read(license, encoding: "UTF-8").lines.first(3).map(&:strip)
  defs_assert head == [ "Creative Commons Legal Code", "", "CC0 1.0 Universal" ], "LICENSE is not the CC0 1.0 text"
end

Given("a definition file changed by hand") do
  defs_committed_root
  @defs_root = DefinitionsSpec.copy_definitions(defs_tmpdir)
  @defs_edited_rel = DefinitionsSpec.topic_rel("diabetes-glycemic-control")
  path = File.join(@defs_root, @defs_edited_rel)
  defs_assert File.file?(path), "#{@defs_edited_rel} is not committed"
  File.write(path, File.read(path, encoding: "UTF-8").sub("Poor control", "poor control"))
end

When("the definitions lock test runs") do
  defs_require_api!
  @defs_root ||= defs_committed_root
  @defs_offenses = Rook::Definitions::Lock.offenses(@defs_root)
end

Then("no file under definitions is a PDF or other binary") do
  binaries = DefinitionsSpec.binary_offenses(@defs_root)
  defs_assert !DefinitionsSpec.files_under(@defs_root).empty?, "definitions/ is empty"
  defs_assert binaries.empty?, "binary files:\n#{binaries.join("\n")}"
  defs_assert @defs_offenses.empty?, "lock offenses:\n#{@defs_offenses.join("\n")}"
end

Then("it fails naming the file") do
  name = File.basename(@defs_edited_rel)
  defs_assert @defs_offenses.any? { |o| o.include?(name) }, "no lock offense names #{name}:\n#{@defs_offenses.join("\n")}"
end

# --- fail closed --------------------------------------------------------------

Given("a text rendering whose sha256 does not match PROVENANCE.md") do
  dir = defs_tmpdir
  @defs_rendering, @defs_provenance, @defs_expected_sha, @defs_actual_sha = DefinitionsSpec.write_mismatched_fixture(dir)
end

Given("extracted text where a topic has no Numerators subsection") do
  dir = defs_tmpdir
  @defs_rendering, @defs_provenance = DefinitionsSpec.write_numberless_fixture(dir)
end

When("the extractor runs") do
  defs_assert File.file?(DefinitionsSpec::CLI), "bin/measure-definitions is missing"
  @defs_out = File.join(defs_tmpdir, "out")
  FileUtils.mkdir_p(@defs_out)
  _stdout, @defs_stderr, @defs_status = DefinitionsSpec.run_cli(
    "extract", DefinitionsSpec::PROGRAM, DefinitionsSpec::RELEASE, "--out", @defs_out,
    "--rendering", @defs_rendering, "--provenance", @defs_provenance
  )
end

Then("it exits non-zero naming the expected and actual hashes") do
  defs_assert !@defs_status.success?, "the extractor exited 0 on a mismatched rendering"
  defs_assert @defs_stderr.include?(@defs_expected_sha), "stderr does not name the expected sha256"
  defs_assert @defs_stderr.include?(@defs_actual_sha), "stderr does not name the actual sha256"
end

Then("it exits non-zero naming the topic and the missing subsection") do
  defs_assert !@defs_status.success?, "the extractor exited 0 with a topic missing Numerators"
  defs_assert @defs_stderr.include?("2.1.2 Diabetes: Glycemic Control"), "stderr does not name the topic:\n#{@defs_stderr}"
  defs_assert @defs_stderr.include?("Numerators"), "stderr does not name the missing subsection:\n#{@defs_stderr}"
end

Then("it writes no definition files") do
  defs_assert defs_nothing_written(@defs_out), "a refused extraction wrote files"
end

Then("it writes no partial file") do
  defs_assert defs_nothing_written(@defs_out), "a failed extraction wrote a partial file"
end
