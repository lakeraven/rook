# frozen_string_literal: true

require "test_helper"
require "json"
require "digest"
require_relative "../support/evidence_chain"

# Evidence-station lint (rook#214): CRS 26.0 measure evidence pinned under
# docs/measures/evidence/crs-v26/; v25 chain kept as history.
#
# In-repo half, enforced here in CI:
#   - every spec extract's checksum matches evidence.lock.json (no silent edits
#     to extracted spec text — re-extract and re-lock instead);
#   - every dossier and parity feature cites evidence that resolves.
# External pins (the source PDF, the BGP M routines) live outside this repo;
# their checksums are recorded in the lockfile at extraction time and
# re-verified by the parity rig, which runs in the workspace checkout.
class EvidenceLockTest < Minitest::Test
  V25_DIR_NAME = "crs-v" + "25" # superseded history evidence tree
  EVIDENCE_V26_DIR = File.expand_path("../../docs/measures/evidence/crs-v26", __dir__).freeze
  EVIDENCE_V25_DIR = File.expand_path("../../docs/measures/evidence/#{V25_DIR_NAME}", __dir__).freeze
  DOSSIER_DIR = File.expand_path("../../docs/measures", __dir__).freeze
  FEATURES_DIR = File.expand_path("../../features/parity", __dir__).freeze
  DRIVER_SELECTION_PATH = File.join(FEATURES_DIR, "support", "driver_selection.rb")
  CRS_PARITY_VERSION_TAG = "@crs-v26".freeze

  EXPECTED_V26_EXTRACTS = %w[
    controlling-high-blood-pressure.txt
    dental.txt
    depression-screening.txt
    diabetes-glycemic-control.txt
    influenza.txt
    populations.txt
  ].freeze

  EXPECTED_V26_SECTIONS = {
    "controlling-high-blood-pressure.txt" => [ "2.6.2" ],
    "dental.txt" => [ "2.2.1", "2.2.2", "2.2.3" ],
    "depression-screening.txt" => [ "2.5.4" ],
    "diabetes-glycemic-control.txt" => [ "2.1.2" ],
    "influenza.txt" => [ "2.3.1" ],
    "populations.txt" => %w[1.2.1 1.2.2 1.2.3]
  }.freeze

  # Docs that are rook's OWN design (divergence-flagged), not encodings of the
  # CRS spec — they carry no spec citations by nature. Explicit allowlist so a
  # new dossier can't silently opt out.
  NON_DOSSIER_DOCS = %w[README.md fhir-mapping.md].freeze

  def v26_lock
    @v26_lock ||= JSON.parse(File.read(File.join(EVIDENCE_V26_DIR, "evidence.lock.json")))
  end

  def v25_lock
    @v25_lock ||= JSON.parse(File.read(File.join(EVIDENCE_V25_DIR, "evidence.lock.json")))
  end

  def dossier_paths
    Dir[File.join(DOSSIER_DIR, "*.md")].reject { |p| NON_DOSSIER_DOCS.include?(File.basename(p)) }
  end

  def parity_feature_paths
    Dir[File.join(FEATURES_DIR, "*.feature")]
  end

  def test_v26_lock_and_extract_offenses_are_empty
    assert_empty EvidenceChain.lock_offenses(EVIDENCE_V26_DIR),
                 "v26 lock offenses:\n#{EvidenceChain.lock_offenses(EVIDENCE_V26_DIR).join("\n")}"
    assert_empty EvidenceChain.extract_offenses(EVIDENCE_V26_DIR),
                 "v26 extract offenses:\n#{EvidenceChain.extract_offenses(EVIDENCE_V26_DIR).join("\n")}"
  end

  def test_v26_lock_pins_exactly_six_spec_extracts
    refute v26_lock.key?("m_source"), "v26 lock must not re-pin M routines"
    assert_equal EXPECTED_V26_EXTRACTS.sort, v26_lock["extracts"].keys.sort
    on_disk = Dir[File.join(EVIDENCE_V26_DIR, "spec", "*")].map { |p| File.basename(p) }.sort
    assert_equal EXPECTED_V26_EXTRACTS.sort, on_disk
  end

  def test_v26_lock_sections_map_matches_extracts
    sections = v26_lock["sections"]
    assert sections.is_a?(Hash), "v26 lock must include a sections map"
    assert_equal EXPECTED_V26_EXTRACTS.sort, sections.keys.sort
    assert_equal EXPECTED_V26_SECTIONS, sections
  end

  def test_v26_populations_extract_section_header_lists_three_parts
    path = File.join(EVIDENCE_V26_DIR, "spec", "populations.txt")
    section_line = File.read(path).lines.find { |l| l.start_with?("Section:") }&.chomp
    refute_nil section_line
    assert_includes section_line, "1.2.1 For All Denominators"
    assert_includes section_line, "1.2.2 Active Clinical Population"
    assert_includes section_line, "1.2.3 User Population"
    assert_operator section_line.count(";"), :>=, 2
  end

  def test_v26_populations_extract_contains_section_121_age_rule
    path = File.join(EVIDENCE_V26_DIR, "spec", "populations.txt")
    body = File.read(path)
    assert_includes body, "patient age is calculated as of the beginning of"
    assert_includes body, "1.2.1     For All Denominators"
  end

  def test_glycemic_dossier_uses_gprama_outside_delta
    path = File.join(DOSSIER_DIR, "diabetes-glycemic-control.md")
    body = File.read(path)
    start_idx = body.lines.index { |l| l.chomp == "## CRS 26.0 delta" }
    outside = if start_idx
      body.lines[0...start_idx].join
    else
      body
    end
    assert_match(/GPRAMA/, outside)
    refute_match(/\bGPRA:\s+User Pop Diabetic/i, outside)
    refute_match(/\bGPRA:\s+Poor control/i, outside)
  end

  def test_populations_dossier_delta_records_no_rook_logic_change
    path = File.join(DOSSIER_DIR, "populations.md")
    body = File.read(path)
    start_idx = body.lines.index { |l| l.chomp == "## CRS 26.0 delta" }
    refute_nil start_idx
    tail = body.lines[(start_idx + 1)..].join
    delta_text = tail.split(/\n## /, 2).first
    assert_includes delta_text, "Rook logic change: none"
  end

  def test_depression_dossier_cites_section_121_populations_age_rule
    path = File.join(DOSSIER_DIR, "depression-screening.md")
    body = File.read(path)
    assert_includes body, "1.2.1"
    assert_match(%r{evidence/crs-v26/spec/populations\.txt}, body)
  end

  def test_dossiers_and_parity_features_pass_citation_lint
    paths = dossier_paths + parity_feature_paths
    refute_empty paths
    offenses = EvidenceChain.citation_offenses(paths, lock: v26_lock)
    assert_empty offenses, "citation offenses:\n#{offenses.join("\n")}"
  end

  def test_every_parity_feature_cites_v26_populations_extract
    parity_feature_paths.each do |feature|
      body = File.read(feature)
      name = File.basename(feature)
      assert_match(%r{evidence/crs-v26/spec/populations\.txt}, body,
                   "#{name} must cite evidence/crs-v26/spec/populations.txt")
    end
  end

  def test_bgp_routine_citations_resolve_against_v25_m_source
    assert_match(/25\.1 Build 98/, v25_lock["m_source"]["bgp_version"], # superseded M pin (v25.1)
                 "M evidence must stay pinned to BGP v25.1 Build 98 in the v25 lock") # superseded
    routines = v25_lock["m_source"]["routines"]

    dossier_paths.each do |path|
      basename = File.basename(path)
      body = File.read(path)
      cited = body.scan(/`(BGPX\w+\.m)`/).flatten
      cited.concat(body.scan(/(BGPX\w+\.m)/).flatten)
      cited.uniq.each do |routine|
        assert routines.key?(routine),
               "#{basename} cites unpinned M routine #{routine}"
      end
    end

    parity_feature_paths.each do |path|
      basename = File.basename(path)
      body = File.read(path)
      cited = body.scan(/(BGPX\w+\.m)/).flatten.uniq
      refute_empty cited, "#{basename} must cite its M evidence routines"
      cited.each do |routine|
        assert routines.key?(routine),
               "#{basename} cites unpinned M routine #{routine}"
      end
    end
  end

  def test_v25_superseded_lockfile_pins_spec_and_m_source
    sha = v25_lock["spec_source"]["sha256"]
    assert_match(/\A[0-9a-f]{64}\z/, sha)
    refute_empty v25_lock["m_source"]["routines"]
    v25_lock["extracts"].each_key do |name|
      head = File.read(File.join(EVIDENCE_V25_DIR, "spec", name)).lines.first(5).join
      assert_match(/EVIDENCE EXTRACT/, head, "#{name} missing provenance header")
      assert_includes head, sha,
                      "#{name} provenance must cite the locked source checksum"
    end
  end

  def test_v25_history_extracts_still_match_lock
    v25_lock["extracts"].each do |name, sha|
      path = File.join(EVIDENCE_V25_DIR, "spec", name)
      assert File.exist?(path), "v25 locked extract missing: #{name}"
      assert_equal sha, Digest::SHA256.file(path).hexdigest,
                   "v25 #{name} differs from locked checksum — history must not rot"
    end
    on_disk = Dir[File.join(EVIDENCE_V25_DIR, "spec", "*")].map { |p| File.basename(p) }
    assert_equal v25_lock["extracts"].keys.sort, on_disk.sort
  end

  def test_every_dossier_has_crs_26_delta_citing_own_v26_extract
    refute_empty dossier_paths
    dossier_paths.each do |path|
      body = File.read(path)
      basename = File.basename(path)
      own_extract = "#{File.basename(basename, ".md")}.txt"
      lines = body.lines
      delta_heading = lines.find { |l| l.chomp == "## CRS 26.0 delta" }
      assert delta_heading, "#{basename} must include a ## CRS 26.0 delta heading"
      start_idx = lines.index(delta_heading)
      rest = lines[(start_idx + 1)..].join
      next_heading = rest.lines.find { |l| l.start_with?("## ") }
      delta_text = if next_heading
        rest.split(next_heading, 2).first
      else
        rest
      end
      assert_match(%r{evidence/crs-v26/spec/#{Regexp.escape(own_extract)}}, delta_text,
                   "#{basename} CRS 26.0 delta must cite its own v26 extract #{own_extract}")
    end
  end

  def test_measures_rb_does_not_label_poor_glycemic_with_gpra_prefix
    path = File.expand_path("../../lib/rook/crs/measures.rb", __dir__)
    body = File.read(path)
    refute_includes body, "GPRA: Poor Glycemic Control",
                    "lib/rook/crs/measures.rb must not use GPRA: Poor Glycemic Control"
  end

  def test_glycemic_parity_feature_description_uses_gprama_denominator
    path = File.join(FEATURES_DIR, "diabetes_glycemic_control.feature")
    body = File.read(path)
    assert_match(/GPRAMA.*denominator/i, body,
                 "diabetes_glycemic_control.feature description must name the GPRAMA denominator")
    refute_match(/The GPRA denominator/i, body,
                 "glycemic feature must not label the denominator with GPRA:")
  end

  def test_glycemic_dossier_delta_records_v25_to_v26_target_change
    path = File.join(DOSSIER_DIR, "diabetes-glycemic-control.md")
    body = File.read(path)
    start_idx = body.lines.index { |l| l.chomp == "## CRS 26.0 delta" }
    refute_nil start_idx, "glycemic dossier needs ## CRS 26.0 delta"
    tail = body.lines[(start_idx + 1)..].join
    delta_text = tail.split(/\n## /, 2).first
    assert_includes delta_text, "12.5%", "delta should cite the v25 annual target"
    assert_includes delta_text, "12.1%", "delta should cite the v26 annual target"
  end

  # -- Dental (rook#121) ---------------------------------------------------------

  DENTAL_BUILD_LINE = "26.0;IHS CLINICAL REPORTING;;FEB 20, 2026;Build 18"
  DENTAL_M_ROUTINES = %w[BGP0D1 BGP0D21 BGP0D211 BGP0D3 BGP0D3A].freeze

  def dental_dossier
    path = File.join(DOSSIER_DIR, "dental.md")
    assert File.exist?(path), "docs/measures/dental.md (the dental dossier) is missing"
    File.read(path)
  end

  def test_dental_dossier_cites_populations_age_rule_and_26_0_m_routines
    body = dental_dossier
    assert_match(%r{evidence/crs-v26/spec/populations\.txt}, body)
    assert_includes body, "1.2.1"
    DENTAL_M_ROUTINES.each do |routine|
      assert_match(/\b#{routine}\b/, body, "dental.md must cite #{routine}")
    end
    assert_includes body, DENTAL_BUILD_LINE, "dental.md must cite the CRS 26.0 build line its M was read from"
  end

  def test_dental_dossier_delta_records_the_three_target_changes
    lines = dental_dossier.lines
    start_idx = lines.index { |l| l.chomp == "## CRS 26.0 delta" }
    refute_nil start_idx, "dental dossier needs ## CRS 26.0 delta"
    delta_text = lines[(start_idx + 1)..].join.split(/\n## /, 2).first
    {
      "Access" => %w[27.0% 27.8%],
      "Sealants" => %w[11.8% 11.8%],
      "Fluoride" => %w[27.4% 28.4%]
    }.each do |measure, (from, to)|
      assert_match(/#{measure}[^\n]*#{Regexp.escape(from)}[^\n]*#{Regexp.escape(to)}/, delta_text,
                   "dental delta must record #{measure} #{from} → #{to} on one line")
    end
  end

  def test_dental_v26_extract_contains_v26_access_target_rate
    extract_path = File.join(EVIDENCE_V26_DIR, "spec", "dental.txt")
    assert File.exist?(extract_path), "v26 dental extract missing"
    assert_includes File.read(extract_path), "achieve the target rate of 27.8%",
                    "v26 dental extract must contain the CRS 26.0 Access target wording"
  end

  def test_fhir_mapping_has_v_dental_and_v_exam_30_rows
    rows = File.read(File.join(DOSSIER_DIR, "fhir-mapping.md")).lines.select { |l| l.start_with?("|") }
    assert rows.any? { |r| r.include?("V DENTAL") && r.include?("https://terminology.lakeraven.com/CodeSystem/rpms-dental-ada") },
           "fhir-mapping.md needs a table row naming V DENTAL with the rpms-dental-ada system"
    assert rows.any? { |r| r.include?("V EXAM 30") && r.include?("https://terminology.lakeraven.com/CodeSystem/pcc-exam") },
           "fhir-mapping.md needs a table row naming V EXAM 30 with the pcc-exam system"
  end

  # -- Influenza (rook#256) ------------------------------------------------------

  INFLUENZA_BUILD_LINE = DENTAL_BUILD_LINE
  INFLUENZA_M_ROUTINES = %w[BGP0D3 BGP0D37 BGP0D36 BGP0UTL1].freeze

  def influenza_dossier
    path = File.join(DOSSIER_DIR, "influenza.md")
    assert File.exist?(path), "docs/measures/influenza.md (the influenza dossier) is missing"
    File.read(path)
  end

  def test_influenza_dossier_cites_populations_and_26_0_m_routines
    body = influenza_dossier
    assert_match(%r{evidence/crs-v26/spec/populations\.txt}, body)
    INFLUENZA_M_ROUTINES.each do |routine|
      assert_match(/\b#{routine}\b/, body, "influenza.md must cite #{routine}")
    end
    assert_includes body, INFLUENZA_BUILD_LINE, "influenza.md must cite the CRS 26.0 build line its M was read from"
  end

  def test_influenza_v26_extract_contains_both_26_0_targets
    extract_path = File.join(EVIDENCE_V26_DIR, "spec", "influenza.txt")
    assert File.exist?(extract_path), "v26 influenza extract missing"
    body = File.read(extract_path)
    assert_includes body, "18.3%", "v26 influenza extract must contain the CRS 26.0 children target"
    assert_includes body, "21.0%", "v26 influenza extract must contain the CRS 26.0 adults target"
  end

  def test_fhir_mapping_has_influenza_rows
    rows = File.read(File.join(DOSSIER_DIR, "fhir-mapping.md")).lines.select { |l| l.start_with?("|") }
    assert rows.any? { |r| r.include?("Immunization") && r.include?("http://hl7.org/fhir/sid/cvx") },
           "fhir-mapping.md needs a table row naming Immunization with the CVX system"
    assert rows.any? { |r| r.include?("NMI") && r.include?("https://terminology.lakeraven.com/CodeSystem/pcc-refusal-reason") },
           "fhir-mapping.md needs a table row naming the NMI refusal with the pcc-refusal-reason system"
    assert rows.any? { |r|
      r.match?(/contraindication/i) &&
        r.include?("https://terminology.lakeraven.com/CodeSystem/rpms-immunization-contraindication")
    }, "fhir-mapping.md needs a table row naming the contraindication with the rpms-immunization-contraindication system"
  end

  def test_glycemic_v26_extract_contains_v26_target_rate
    extract_path = File.join(EVIDENCE_V26_DIR, "spec", "diabetes-glycemic-control.txt")
    assert File.exist?(extract_path), "v26 glycemic extract missing"
    assert_includes File.read(extract_path), "achieve the target rate of 12.1%",
                    "v26 glycemic extract must contain the CRS 26.0 target wording"
  end

  def test_parity_features_stay_loud_on_tags_and_dossiers
    parity_feature_paths.each do |feature|
      body = File.read(feature)
      name = File.basename(feature)

      dossier = body[%r{docs/measures/([\w-]+\.md)}, 1]
      assert dossier && File.exist?(File.join(DOSSIER_DIR, dossier)),
             "#{name} must cite an existing dossier"
      assert_match(%r{features/parity/VOCABULARY\.md}, body,
                   "#{name} must cite the seed vocabulary")

      lines = body.lines.map(&:strip)
      feature_index = lines.index { |l| l.start_with?("Feature:") }
      refute_nil feature_index, "#{name} has no Feature: line"
      # The rook driver exists (Rook::Crs) — parity features run in CI, so
      # the tag line carries @crs-v26 (version pin) and must NOT reintroduce
      # @wip, which would silently exclude them from the CI cucumber run.
      tag_line = lines[0...feature_index].reverse.find { |l| !l.empty? && !l.start_with?("#") }
      assert_includes tag_line.to_s.split, CRS_PARITY_VERSION_TAG,
                      "#{name}: #{CRS_PARITY_VERSION_TAG} version tag must be on the Feature's tag line"
      refute_includes tag_line.to_s.split, "@wip",
                      "#{name}: parity features must not be excluded from CI via @wip"
    end
  end

  def test_parity_driver_hook_pins_same_crs_version_tag_as_features
    body = File.read(DRIVER_SELECTION_PATH)
    before_tags = body.scan(/Before\(["']([^"']+)["']\)/).flatten
    refute_empty before_tags,
                 "driver_selection.rb must declare at least one Before(...) hook"
    assert_includes before_tags, CRS_PARITY_VERSION_TAG,
                    "driver_selection.rb Before hook must use #{CRS_PARITY_VERSION_TAG}, " \
                    "matching parity feature tag lines (found: #{before_tags.inspect})"
  end

  def test_steps_are_a_live_typed_driver
    steps = File.read(File.join(FEATURES_DIR, "step_definitions", "parity_steps.rb"))

    definitions = steps.scan(/^(?:Given|When|Then)\(/).size
    assert_operator definitions, :>, 15, "typed vocabulary unexpectedly small"

    # The driver landed with Rook::Crs — no step may regress to pending.
    refute_match(/\bpending\(/, steps.gsub(/^#.*$/, ""),
                 "parity steps must exercise the engine, not raise pending")

    # The vocabulary must stay typed: no catch-all fact parser. A regex that
    # swallows arbitrary English after has/had/is recreates the "parser, not a
    # vocabulary" hole — new facts get new steps instead.
    refute_match(/\(\.\+\)\$/, steps.gsub(/^#.*$/, ""),
                 "no step may end in an untyped catch-all capture")
  end
end
