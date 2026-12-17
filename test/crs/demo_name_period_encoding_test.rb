# frozen_string_literal: true

require "test_helper"
require "date"
require "rook/crs/national_gpra_report"
require_relative "../../features/crs/support/demo_patient_fixture"

# CRS 26.0 §1.2.1, issue #246: a name period date that is not valid UTF-8 is
# malformed. The name side reads unreadable and demo_status never raises; a
# true DPST flag still makes the patient DEMO.
class DemoNamePeriodEncodingTest < Minitest::Test
  F = DemoPatientFixture
  AS_OF = Date.new(2025, 12, 31)

  def test_invalid_utf8_period_start_or_end_is_malformed
    %w[start end].each do |key|
      bad = "\xFF2025-01-01".dup.force_encoding(Encoding::UTF_8)
      demo = { "text" => F::DEMO_NAME, "period" => { key => bad } }
      sibling = [ { "use" => "official", "text" => F::ORDINARY_NAME },
                  { "use" => "old", "text" => "TESTFAMILY,BETA", "period" => { key => bad.dup } } ]
      [ [ demo ], sibling ].each do |names|
        assert_equal :unreadable, status(names, flag: false), "period.#{key} invalid UTF-8, flag false"
        assert_equal :demo, status(names, flag: true), "period.#{key} invalid UTF-8, flag true"
      end
    end
  end

  private

  def status(names, flag:)
    patient = { "resourceType" => "Patient", "id" => "P-ENC-1", "birthDate" => "1970-01-15",
                "name" => names, "extension" => [ F.demo_extension(flag) ] }
    Rook::Crs::Population.new([ patient ]).record("P-ENC-1").demo_status(AS_OF)
  end
end
