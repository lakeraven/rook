# frozen_string_literal: true

require "test_helper"
require "rook/site_profile"
require "yaml"
require "tempfile"

class Rook::SiteProfileTest < Minitest::Test
  SYNTHETIC_FIXTURE = File.expand_path("../fixtures/site_profiles/synthetic_site.yml", __dir__)

  REFERENCE_YAML = <<~YAML
    version: "1"
    clinic_map:
      source: department
      system: https://example.org/synthetic-site/department
      entries:
        - code: DEPT-FM
          ihs_clinic: "01"
          service_category: ambulatory
  YAML

  def test_load_reads_yaml_and_exposes_readers
    path = write_profile_file(REFERENCE_YAML)
    profile = Rook::SiteProfile.load(path)

    assert_equal "1", profile.version
    assert_equal "department", profile.source
    assert_equal "https://example.org/synthetic-site/department", profile.system
  end

  def test_load_synthetic_fixture_covers_all_service_categories
    profile = Rook::SiteProfile.load(SYNTHETIC_FIXTURE)

    assert_equal "1", profile.version
    assert_equal "department", profile.source
  end

  def test_new_accepts_string_keyed_hash
    profile = Rook::SiteProfile.new(YAML.safe_load(REFERENCE_YAML, permitted_classes: [], aliases: false))

    assert_equal "1", profile.version
    assert_equal "department", profile.source
  end

  def test_rejects_missing_version
    assert_invalid_profile(valid_hash.except("version"), field: "version")
  end

  def test_rejects_empty_version
    assert_invalid_profile(valid_hash.merge("version" => ""), field: "version")
  end

  def test_rejects_integer_version
    assert_invalid_profile(valid_hash.merge("version" => 1), field: "version")
  end

  def test_rejects_version_with_leading_or_trailing_whitespace
    assert_invalid_profile(valid_hash.merge("version" => " 1 "), field: "version")
  end

  def test_rejects_version_with_invisible_character
    assert_invalid_profile(valid_hash.merge("version" => "1\u200B"), field: "version")
  end

  def test_rejects_unknown_top_level_key
    assert_invalid_profile(valid_hash.merge("bogus" => 1))
  end

  def test_rejects_missing_clinic_map
    assert_invalid_profile(valid_hash.except("clinic_map"), field: "clinic_map")
  end

  def test_rejects_clinic_map_not_a_hash
    assert_invalid_profile(valid_hash.merge("clinic_map" => []), field: "clinic_map")
  end

  def test_rejects_unknown_clinic_map_key
    hash = valid_hash.dup
    hash["clinic_map"] = hash["clinic_map"].merge("extra" => 1)
    assert_invalid_profile(hash)
  end

  def test_rejects_missing_source
    hash = valid_hash.dup
    hash["clinic_map"] = hash["clinic_map"].except("source")
    assert_invalid_profile(hash, field: "source")
  end

  def test_rejects_invalid_source
    hash = valid_hash.dup
    hash["clinic_map"]["source"] = "ward"
    assert_invalid_profile(hash, field: "source")
  end

  %w[department location encounter_type].each do |source|
    define_method(:"test_accepts_source_#{source}") do
      hash = valid_hash.dup
      hash["clinic_map"]["source"] = source
      profile = Rook::SiteProfile.new(hash)
      assert_equal source, profile.source
    end
  end

  def test_rejects_missing_system
    hash = valid_hash.dup
    hash["clinic_map"] = hash["clinic_map"].except("system")
    assert_invalid_profile(hash, field: "system")
  end

  def test_rejects_system_not_a_string
    hash = valid_hash.dup
    hash["clinic_map"]["system"] = 1
    assert_invalid_profile(hash, field: "system")
  end

  def test_rejects_system_without_uri_scheme
    hash = valid_hash.dup
    hash["clinic_map"]["system"] = "example.org/synthetic-site/department"
    assert_invalid_profile(hash, field: "system")
  end

  def test_accepts_http_system
    hash = valid_hash.dup
    hash["clinic_map"]["system"] = "http://example.org/synthetic-site/department"
    assert_equal "http://example.org/synthetic-site/department", Rook::SiteProfile.new(hash).system
  end

  def test_accepts_urn_system
    hash = valid_hash.dup
    hash["clinic_map"]["system"] = "urn:oid:2.16.840.1.113883.4.642"
    assert_equal "urn:oid:2.16.840.1.113883.4.642", Rook::SiteProfile.new(hash).system
  end

  def test_rejects_missing_entries
    hash = valid_hash.dup
    hash["clinic_map"] = hash["clinic_map"].except("entries")
    assert_invalid_profile(hash, field: "entries")
  end

  def test_rejects_entries_not_a_list
    hash = valid_hash.dup
    hash["clinic_map"]["entries"] = {}
    assert_invalid_profile(hash, field: "entries")
  end

  def test_rejects_empty_entries
    hash = valid_hash.dup
    hash["clinic_map"]["entries"] = []
    assert_invalid_profile(hash, field: "entries")
  end

  def test_rejects_entry_not_a_hash
    hash = valid_hash.dup
    hash["clinic_map"]["entries"] = [ "DEPT-FM" ]
    assert_invalid_profile(hash)
  end

  def test_rejects_unknown_entry_key
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0] = hash["clinic_map"]["entries"][0].merge("bogus" => 1)
    assert_invalid_profile(hash)
  end

  def test_rejects_missing_entry_code
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0] = hash["clinic_map"]["entries"][0].except("code")
    assert_invalid_profile(hash, field: "code")
  end

  def test_rejects_empty_entry_code
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["code"] = ""
    assert_invalid_profile(hash, field: "code")
  end

  def test_rejects_entry_code_not_a_string
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["code"] = 1
    assert_invalid_profile(hash, field: "code")
  end

  def test_rejects_entry_code_with_edge_whitespace
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["code"] = " DEPT-FM"
    assert_invalid_profile(hash, field: "code")
  end

  def test_rejects_entry_code_with_control_character
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["code"] = "DEPT\u200BFM"
    assert_invalid_profile(hash, field: "code")
  end

  def test_rejects_duplicate_entry_code
    hash = valid_hash.dup
    hash["clinic_map"]["entries"] << hash["clinic_map"]["entries"][0].dup
    assert_invalid_profile(hash, duplicated_code: "DEPT-FM")
  end

  def test_rejects_missing_ihs_clinic
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0] = hash["clinic_map"]["entries"][0].except("ihs_clinic")
    assert_invalid_profile(hash, field: "ihs_clinic")
  end

  def test_rejects_ihs_clinic_integer
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["ihs_clinic"] = 1
    assert_invalid_profile(hash, field: "ihs_clinic")
  end

  def test_rejects_ihs_clinic_single_character_string
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["ihs_clinic"] = "1"
    assert_invalid_profile(hash, field: "ihs_clinic")
  end

  def test_rejects_ihs_clinic_three_digit_string
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["ihs_clinic"] = "001"
    assert_invalid_profile(hash, field: "ihs_clinic")
  end

  def test_rejects_missing_service_category
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0] = hash["clinic_map"]["entries"][0].except("service_category")
    assert_invalid_profile(hash, field: "service_category")
  end

  def test_rejects_service_category_wrong_case
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["service_category"] = "Ambulatory"
    assert_invalid_profile(hash, field: "service_category")
  end

  def test_rejects_service_category_abbreviation
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["service_category"] = "AMB"
    assert_invalid_profile(hash, field: "service_category")
  end

  %w[ambulatory observation hospitalization telemedicine].each do |category|
    define_method(:"test_accepts_service_category_#{category.tr(" ", "_")}") do
      hash = valid_hash.dup
      hash["clinic_map"]["entries"][0]["service_category"] = category
      Rook::SiteProfile.new(hash)
    end
  end

  def test_accepts_service_category_day_surgery
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["service_category"] = "day surgery"
    Rook::SiteProfile.new(hash)
  end

  def test_accepts_service_category_in_hospital
    hash = valid_hash.dup
    hash["clinic_map"]["entries"][0]["service_category"] = "in-hospital"
    Rook::SiteProfile.new(hash)
  end

  def test_version_is_frozen_after_load
    profile = Rook::SiteProfile.load(write_profile_file(REFERENCE_YAML))
    assert profile.version.frozen?
  end

  def test_load_raises_for_missing_file
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load("/no/such/missing-site-profile.yml")
    end
    assert_includes error.message, "missing-site-profile.yml"
  end

  def test_load_raises_for_yaml_syntax_error
    path = write_profile_file("version: [\n")
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.load(path) }
    assert_includes error.message, File.basename(path)
  end

  def test_load_raises_for_yaml_alias
    yaml = <<~YAML
      version: "1"
      clinic_map: &map
        source: department
        system: https://example.org/synthetic-site/department
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
      bogus: *map
    YAML
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(write_profile_file(yaml))
    end
    refute_empty error.message
  end

  def test_load_raises_for_non_hash_document
    path = write_profile_file("- DEPT-FM\n")
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.load(path) }
    assert_includes error.message, File.basename(path)
  end

  def test_load_raises_for_empty_profile_file
    file = Tempfile.new([ "empty-profile", ".yml" ])
    file.close
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.load(file.path) }
    assert_includes error.message, File.basename(file.path)
  end

  def test_load_raises_for_invalid_utf8_bytes
    file = Tempfile.new([ "bad-encoding", ".yml" ])
    File.binwrite(file.path, "version: \"1\"\n\xFFclinic_map: {}\n")
    file.close
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.load(file.path) }
    assert_includes error.message, File.basename(file.path)
  end

  def test_load_reads_utf8_regardless_of_default_external_encoding
    yaml = REFERENCE_YAML.gsub("DEPT-FM", "DÉPT-FM")
    path = write_profile_file(yaml)
    previous_external = Encoding.default_external
    previous_verbose = Warning[:deprecated]
    begin
      Warning[:deprecated] = false
      Encoding.default_external = "US-ASCII"
      profile = Rook::SiteProfile.load(path)
      assert_equal "department", profile.source
    ensure
      Encoding.default_external = previous_external
      Warning[:deprecated] = previous_verbose
    end
  end

  private

  def valid_hash
    YAML.safe_load(REFERENCE_YAML, permitted_classes: [], aliases: false)
  end

  def assert_invalid_profile(hash, field: nil, duplicated_code: nil)
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) { Rook::SiteProfile.new(hash) }
    refute_empty error.message
    assert_includes error.message, field if field
    assert_includes error.message, duplicated_code if duplicated_code
  end

  def write_profile_file(yaml)
    file = Tempfile.new([ "site-profile", ".yml" ])
    file.write(yaml)
    file.close
    file.path
  end
end
