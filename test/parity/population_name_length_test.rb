# frozen_string_literal: true

require "test_helper"
require_relative "../../features/parity/support/parity_population"

# The live seeding harness suffixes each shipped population name with four
# random letters, and CRS reads a patient name back only up to 22
# characters. Every shipped name therefore stays at most 18 characters, so
# the suffixed name fits (rook#150: "ZZROOKPARITY,VESPER" plus four letters
# broke CRS name read-back for RP022 on the twin).
class PopulationNameLengthTest < Minitest::Test
  POP = ParityHarness::ParityPopulation
  LIVE_SUFFIX = 4
  CRS_NAME_LIMIT = 22
  MAX_SHIPPED = CRS_NAME_LIMIT - LIVE_SUFFIX

  def test_every_shipped_population_name_is_at_most_18_characters
    long = POP.load.patients.select { |patient| patient.name.length > MAX_SHIPPED }
    assert_empty long.map { |patient| "#{patient.parity_id} #{patient.name} (#{patient.name.length})" },
      "shipped names longer than #{MAX_SHIPPED} characters overflow CRS read-back with the live suffix"
  end

  def test_dental_patients_rp022_and_rp025_carry_the_short_given_names
    names = POP.load.patients.to_h { |patient| [ patient.parity_id, patient.name ] }
    assert_equal "ZZROOKPARITY,VELL", names.fetch("RP022")
    assert_equal "ZZROOKPARITY,YEW", names.fetch("RP025")
  end
end
