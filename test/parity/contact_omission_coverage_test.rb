# frozen_string_literal: true

require "test_helper"
require "digest"
require "fileutils"
require "json"
require "tmpdir"
require_relative "../support/contact_omission"

# Gate round 1 (rook#245): the lint covers every rendering and v25 extract, not
# only the files the list happens to name. All names here are invented.
class ContactOmissionCoverageTest < Minitest::Test
  MARKER = ContactOmission::MARKER
  RAW = "1.1 Owner and Contact\n          Avery Testperson, MD\n\n1.2 Text\n"
  OMITTED = "1.1 Owner and Contact\n          #{MARKER}\n\n1.2 Text\n".freeze

  def entry
    { "rendering_sha256" => Digest::SHA256.hexdigest(RAW), "omitted_sha256" => Digest::SHA256.hexdigest(OMITTED),
      "lines" => [ { "line" => 2, "sha256" => Digest::SHA256.hexdigest("          Avery Testperson, MD") } ] }
  end

  def offenses(files, listed)
    Dir.mktmpdir("contact-coverage-") do |root|
      files.each do |relative, body|
        FileUtils.mkdir_p(File.dirname(File.join(root, relative)))
        File.write(File.join(root, relative), body)
      end
      list = File.join(root, "contact_omissions.json")
      File.write(list, JSON.generate("marker" => MARKER, "files" => listed))
      ContactOmission.offenses(root, list_path: list)
    end
  end

  def test_an_unlisted_v25_extract_is_an_offense
    found = offenses({ "crs-v25/spec/a.txt" => OMITTED, "crs-v25/spec/b.txt" => RAW }, "crs-v25/spec/a.txt" => entry)

    assert_includes found, "crs-v25/spec/b.txt: not in the omission list"
    refute(found.any? { |offense| offense.include?("Testperson") })
  end

  def test_an_unlisted_source_rendering_is_an_offense
    found = offenses({ "crs-v27/source/next.txt" => RAW }, {})

    assert_includes found, "crs-v27/source/next.txt: not in the omission list"
  end

  def test_an_empty_list_does_not_pass_a_committed_name
    refute_empty offenses({ "crs-v25/spec/a.txt" => RAW }, {})
  end

  def test_listed_files_and_v26_extracts_pass
    assert_empty offenses({ "crs-v25/spec/a.txt" => OMITTED, "crs-v26/spec/x.txt" => "Measure logic.\n" },
                          "crs-v25/spec/a.txt" => entry)
  end

  def test_the_rendering_mode_lint_also_checks_the_reviewed_omitted_sha256
    variant = "1.1 Owner and Contact\n\t\t#{MARKER}\r\n\n1.2 Text\n"

    assert_includes ContactOmission.lint_file("x.txt", variant, entry, rendering: RAW),
                    "x.txt: sha256 is not the reviewed omitted sha256"
    assert_empty ContactOmission.lint_file("x.txt", OMITTED, entry, rendering: RAW)
  end

  def test_omit_refuses_line_zero_from_an_entry_that_skipped_load_list
    zero = entry.merge("lines" => [ { "line" => 0, "sha256" => Digest::SHA256.hexdigest("1.2 Text") } ])

    assert_raises(ContactOmission::Refused) { ContactOmission.omit(RAW, zero) }
  end

  def test_the_committed_list_covers_every_rendering_and_v25_extract
    root = File.dirname(ContactOmission::LIST)
    covered = Dir.glob(ContactOmission::COVERED, base: root).sort

    assert_equal covered, ContactOmission.load_list.fetch("files").keys.sort
  end
end
