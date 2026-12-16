# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Codes in the CRS v26.0 definitions (rook#232 amendment). A labelled code run
# continues past code descriptions and "old codes"; parenthesised text and prose
# numbers are never codes; a footnote reference numeral after a code is not a code;
# a hyphen range whose sides have the same length is a range.
class DefinitionsCodesTest < Minitest::Test
  include DefinitionsTestHelpers

  def code(label, value, through = nil) = { "label" => label, "code" => value, "through" => through }

  # The one clause of the topic whose text includes `needle`.
  def clause_with(slug, needle)
    found = D.topic_clauses(committed_topic(slug)).select { |c| c["text"].include?(needle) }
    assert_equal 1, found.size, "#{slug}: expected one clause printing #{needle.inspect}, found #{found.map { |c| c['id'] }}"
    found.first
  end

  def assert_codes_in_order(clause, expected)
    codes = clause["codes"]
    expected.each { |entry| assert_includes codes, entry, "#{clause['id']} codes" }
    positions = expected.map { |entry| codes.index(entry) }
    assert_equal positions.sort, positions, "#{clause['id']}: codes are in order of appearance"
  end

  def code_values(clause) = clause["codes"].map { |entry| entry["code"] }

  def test_footnote_reference_numerals_are_not_codes
    other = clause(committed_topic("diabetic-retinopathy")["definitions"], "diabetic-retinopathy#definition-other-eye-exam")
    clinic = other["codes"].select { |entry| entry["label"] == "Clinic codes" }.map { |entry| entry["code"] }
    assert_equal %w[17 18], clinic, "Clinic codes 17 7 or 18 8: 7 and 8 are footnote references"
    %w[5 6 7 8].each { |numeral| refute_includes code_values(other), numeral, "#{other['id']}: #{numeral} is a footnote reference" }
  end

  def test_a_mammogram_cpt_run_continues_past_old_codes
    mammogram = clause(committed_topic("cancer-screening-mammogram-rates")["definitions"],
                       "cancer-screening-mammogram-rates#definition-mammogram")
    assert_codes_in_order(mammogram, [ code("CPT", "77046", "77049"), code("CPT", "77052", "77059"),
                                       code("CPT", "G0202"), code("CPT", "G0279") ])
    refute_includes mammogram["codes"], code("CPT", "77046"), "through77049 (glued) is still a range end"
  end

  def test_clinic_codes_continue_past_parenthesised_descriptions
    exclusions = clause_with("diabetes-blood-pressure-control", "23 (Surgical)")
    assert_codes_in_order(exclusions, %w[23 30 44 79 C1 D4].map { |value| code("Clinic code", value) })
    refute_includes code_values(exclusions), "ER", "parenthesised text is never codes"
  end

  def test_retinal_exam_cpt_run_continues_past_descriptions
    exam = clause(committed_topic("diabetic-retinopathy")["definitions"], "diabetic-retinopathy#definition-diabetic-retinal-exam")
    assert_codes_in_order(exam, %w[2021F 2022F 2023F G2102].map { |value| code("CPT", value) })
    %w[3 4].each { |numeral| refute_includes code_values(exam), numeral, "#{exam['id']}: prose numeral #{numeral}" }
  end

  def test_esrd_cpt_run_continues_past_old_codes
    esrd = clause_with("diabetes-nephropathy-assessment", "ESRD diagnosis or treatment")
    assert_codes_in_order(esrd, [ code("CPT", "90918", "90925"), code("CPT", "90935") ])
  end

  def test_parenthesised_exclusions_are_not_codes
    mi = clause_with("statin-therapy-to-reduce-cardiovascular-disease-risk-in-patients-with-diabetes", "(excluding I21.A1)")
    assert_codes_in_order(mi, %w[I21.* I22.0 I22.1 I22.8 I22.9].map { |value| code("ICD-10", value) })
    refute_includes code_values(mi), "I21.A1", "I21.A1 is printed as an exclusion inside parentheses"
  end

  def test_equal_length_hyphen_ranges_split_and_loinc_codes_do_not
    clauses = committed_topics.flat_map { |topic| D.topic_clauses(topic) }

    cvx = clauses.select { |c| c["text"].include?("200-202") }
    refute_empty cvx, "no clause prints CVX 200-202"
    cvx.each do |c|
      assert c["codes"].any? { |entry| entry.values_at("code", "through") == %w[200 202] }, "#{c['id']}: 200-202 is a range"
      refute_includes code_values(c), "200-202"
    end

    icd = clauses.select { |c| c["text"].include?("I23.0-I23.6") }
    refute_empty icd, "no clause prints I23.0-I23.6"
    icd.each do |c|
      assert_includes c["codes"], code("ICD-10", "I23.0", "I23.6"), "#{c['id']}: I23.0-I23.6 is a range"
    end

    a1c = clause(glycemic["definitions"], "diabetes-glycemic-control#definition-a1c")
    loinc = a1c["codes"].find { |entry| entry["code"] == "17855-8" }
    assert loinc, "#{a1c['id']}: LOINC 17855-8 is one code"
    assert_nil loinc["through"], "17855-8 has unequal sides: one code, not a range"
  end

  def test_prose_numbers_are_not_codes
    a1c = clause(glycemic["definitions"], "diabetes-glycemic-control#definition-a1c")
    %w[7 8 9].each { |numeral| refute_includes code_values(a1c), numeral, "A1c less than (<) #{numeral} is prose" }
  end
end
