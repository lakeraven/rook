# frozen_string_literal: true

require "test_helper"
require "tempfile"
require "tmpdir"

class Rook::SiteProfileRound2Test < Minitest::Test
  DEPARTMENT = "https://example.org/synthetic-site/department"

  def test_inline_hash_merge_key_is_rejected
    yaml = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
            <<: {ihs_clinic: "30", service_category: hospitalization}
    YAML

    assert_load_rejected yaml, "merge key << is not allowed"
  end

  def test_sequence_merge_key_is_rejected
    yaml = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
            <<: [
              {ihs_clinic: "30", service_category: hospitalization},
              {ihs_clinic: "01", service_category: ambulatory}
            ]
    YAML

    assert_load_rejected yaml, "merge key << is not allowed"
  end

  def test_top_level_merge_key_is_rejected
    yaml = <<~YAML
      version: "1"
      <<: {version: "2"}
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
    YAML

    assert_load_rejected yaml, "merge key << is not allowed"
  end

  # Psych merges a quoted or literal "<<" key too: the node tag stays nil,
  # so the string-tag guard in Psych does not apply and the merge overrides
  # the explicit version.
  def test_quoted_and_literal_merge_keys_are_rejected
    quoted = <<~YAML
      version: "1"
      "<<": {version: "2"}
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
    YAML
    literal = <<~YAML
      version: "1"
      ? |-
        <<
      : {version: "2"}
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
    YAML

    [ quoted, quoted.sub('"<<"', "'<<'"), literal ].each do |yaml|
      assert_load_rejected yaml, "merge key << is not allowed"
    end
  end

  def test_explicit_yaml_tags_are_rejected
    float_tag = <<~YAML
      version: !!float x
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
    YAML
    string_tag = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: !!str "01"
            service_category: ambulatory
    YAML
    custom_tag = <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: !foo ambulatory
    YAML

    [ float_tag, string_tag, custom_tag ].each do |yaml|
      error = assert_load_rejected(yaml, "tags are not allowed")
      refute_includes error.message, "Float()"
    end
  end

  def test_load_rejects_a_directory
    Dir.mktmpdir("site-profile-round2") do |dir|
      error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
        Rook::SiteProfile.load(dir)
      end

      assert_includes error.message, File.basename(dir)
      assert_includes error.message, "profile must be a regular file"
    end
  end

  def test_load_reads_a_regular_file
    profile = Rook::SiteProfile.load(write_yaml(valid_yaml))

    assert_equal "1", profile.version
    assert_equal "department", profile.source
  end

  private

  def valid_yaml
    <<~YAML
      version: "1"
      clinic_map:
        source: department
        system: #{DEPARTMENT}
        entries:
          - code: DEPT-FM
            ihs_clinic: "01"
            service_category: ambulatory
    YAML
  end

  def assert_load_rejected(yaml, message)
    path = write_yaml(yaml)
    error = assert_raises(Rook::SiteProfile::InvalidProfileError) do
      Rook::SiteProfile.load(path)
    end
    assert_includes error.message, File.basename(path)
    assert_includes error.message, message
    error
  end

  def write_yaml(yaml)
    file = Tempfile.new([ "site-profile-round2", ".yml" ])
    file.binmode
    file.write(yaml)
    file.close
    file.path
  end
end
