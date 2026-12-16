# frozen_string_literal: true

require_relative "../support/definitions_test_helpers"

# Codes in the CRS v26.0 definitions (rook#232 amendment). A labelled code run
# continues past code descriptions and "old codes"; parenthesised text and prose
# numbers are never codes; a footnote reference numeral after a code is not a code;
# a hyphenated `X-Y` is one code only in the LOINC shape (digits, hyphen, one check
# digit); otherwise, when both sides are code-shaped, it is a range whatever their lengths.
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

  # --- Amendment, round 2 ---------------------------------------------------

  STATIN_TOPICS = %w[
    statin-therapy-to-reduce-cardiovascular-disease-risk-in-patients-with-diabetes
    statin-therapy-for-the-prevention-and-treatment-of-cardiovascular-disease
  ].freeze

  def all_clauses = committed_topics.flat_map { |topic| D.topic_clauses(topic) }

  # After `]` a run continues when the next tokens are and/or/, followed by a code (R:848-849, R:3753-3754).
  def test_a_code_run_continues_after_a_bracket_and_a_connector
    STATIN_TOPICS.each do |slug|
      allergy = clause(committed_topic(slug)["definitions"], "#{slug}#definition-statin-associated-muscle-symptoms-or-an-allergy")
      assert_includes allergy["codes"], code("POV ICD-9", "995.0", "995.3")
      assert_includes allergy["codes"], code("POV ICD-9", "E942.9"), "#{slug}: `[BGP ASA ALLERGY 995.0-995.3] and E942.9`"
      printings = allergy["text"].scan("995.0 through 995.3").size
      ranges = allergy["codes"].count { |entry| entry.values_at("code", "through") == %w[995.0 995.3] }
      assert_equal printings, ranges, "#{slug}: 995.0 through 995.3 is recorded once per printing"
    end
  end

  # `[` glued to a code ends the code (R:3843).
  def test_a_bracket_glued_to_a_code_ends_the_code
    slug = "statin-therapy-for-the-prevention-and-treatment-of-cardiovascular-disease"
    hep_b = clause(committed_topic(slug)["definitions"], "#{slug}#definition-hepatitis-b-definition")
    assert_codes_in_order(hep_b, %w[B16.* B18.0 B18.1 B19.1*].map { |value| code("ICD-10", value) })
    assert_includes hep_b["taxonomies"], "BGP ECQM HEP B DXS"
    refute code_values(hep_b).any? { |value| value.include?("[") }, "no code holds a bracket"
  end

  # `WITH` directly followed by a code is a connector (R:1028).
  def test_with_followed_by_a_code_continues_the_run
    slug = "diabetes-nephropathy-assessment"
    uacr = clause(committed_topic(slug)["definitions"], "#{slug}#definition-urine-albumin-to-creatinine-ratio")
    label = "Current Procedural Terminology (CPT)"
    assert_codes_in_order(uacr, [ code(label, "82043"), code(label, "82570") ])
  end

  # `with modifier 09950` (R:2415): a modifier is not a code of the label's system.
  def test_a_modifier_is_not_a_code
    offenders = all_clauses.select { |c| code_values(c).include?("09950") }.map { |c| c["id"] }
    assert_empty offenders, "09950 is a modifier, not a code"
  end

  # SNOMED codes are recorded with the label as printed; `SNOMED data set ...` records none.
  def test_snomed_codes_are_recorded_and_data_sets_are_not
    expected = [
      [ "alcohol-screening", "SNOMED", "408947007" ],
      [ "intimate-partner-domestic-violence-screening", "SNOMED", "413457006" ],
      [ "screening-brief-intervention-and-referral-to-treatment-sbirt", "SNOMED code", "408947007" ],
      [ "tobacco-use-and-exposure-assessment", "SNOMED", "408939007" ]
    ]
    found = committed_topics.flat_map do |topic|
      D.topic_clauses(topic).flat_map do |c|
        c["codes"].select { |entry| entry["label"].match?(/\ASNOMED\b/i) }
                  .map { |entry| [ topic["slug"], entry["label"], entry["code"] ] }
      end
    end
    assert_equal expected, found.sort, "SNOMED-labelled codes across the release"
  end

  def test_a_snomed_data_set_records_no_snomed_code
    data_sets = all_clauses.select { |c| c["text"].include?("SNOMED data set PXRM DIABETES") }
    refute_empty data_sets, "no clause prints SNOMED data set PXRM DIABETES"
    data_sets.each do |c|
      next if c["text"].match?(/SNOMED (?:code )?\d/)

      refute c["codes"].any? { |entry| entry["label"].match?(/SNOMED/i) }, "#{c['id']}: a data set name is not a SNOMED code"
    end
  end

  # Labels match case-insensitively; the recorded label is as printed (R:3525, R:3976).
  def test_a_lower_case_label_records_its_code
    { "controlling-high-blood-pressure-million-hearts" => "#definition-pregnancy-definition",
      "hiv-screening" => "#definition-pregnancy" }.each do |slug, id|
      pregnancy = clause(committed_topic(slug)["definitions"], "#{slug}#{id}")
      assert_includes pregnancy["text"], "(clinic code 39)"
      assert_includes pregnancy["codes"], code("clinic code", "39"), "#{slug}: (clinic code 39)"
    end
  end

  # --- Amendment, round 3 ---------------------------------------------------
  #
  # `[All] Patient Education codes containing` (case-insensitive) is a code label, recorded as
  # printed from `Patient`. Quoted strings (“TO-”) hold no digit and are not codes; `(old codes)`
  # is transparent; `SNOMED` inside the list starts its own run with its own label.

  EDUCATION = "Patient Education codes containing"

  def education_codes(clause, label = EDUCATION) = clause["codes"].select { |entry| entry["label"] == label }

  # R:2662-2665
  def test_tobacco_patient_education_codes_are_recorded_under_their_label
    slug = "tobacco-use-and-exposure-assessment"
    screening = clause(committed_topic(slug)["definitions"], "#{slug}#definition-tobacco-screening")
    assert_codes_in_order(screening, [ code(EDUCATION, "305.1"), code(EDUCATION, "305.1*"),
                                       code(EDUCATION, "649.00", "649.04"), code(EDUCATION, "Z87.891"),
                                       code(EDUCATION, "D1320"), code(EDUCATION, "99406"),
                                       code(EDUCATION, "1034F"), code(EDUCATION, "G9458") ])
    assert_includes screening["codes"], code("SNOMED", "408939007"), "#{slug}: SNOMED keeps its own label"
  end

  # R:3010-3014: the label is recorded from `Patient`, without the leading `All`.
  def test_alcohol_patient_education_codes_are_recorded_under_their_label
    slug = "alcohol-screening"
    education = clause(committed_topic(slug)["definitions"], "#{slug}#definition-alcohol-related-patient-education")
    assert_includes education["text"], "All #{EDUCATION}"
    assert_codes_in_order(education, [ code(EDUCATION, "F10.1*"), code(EDUCATION, "F10.20"),
                                       code(EDUCATION, "F10.220", "F10.29"), code(EDUCATION, "G62.1"),
                                       code(EDUCATION, "99408"), code(EDUCATION, "3016F") ])
    assert_includes education["codes"], code("SNOMED", "408947007"), "#{slug}: SNOMED keeps its own label"
    refute education["codes"].any? { |entry| entry["label"].start_with?("All ") }, "the label starts at `Patient`"
  end

  # R:3135-3136
  def test_sbirt_patient_education_codes_are_recorded_under_their_label
    slug = "screening-brief-intervention-and-referral-to-treatment-sbirt"
    label = "Patient education code containing"
    bni = clause(committed_topic(slug)["definitions"], "#{slug}#definition-bni-bi")
    assert_codes_in_order(bni, [ code(label, "G0396"), code(label, "H0050"), code(label, "96150", "96155") ])
    assert_includes bni["codes"], code("SNOMED code", "408947007"), "#{slug}: SNOMED code keeps its own label"
  end

  # R:3219-3222
  def test_ipv_patient_education_codes_are_recorded_under_their_label
    slug = "intimate-partner-domestic-violence-screening"
    screening = clause(committed_topic(slug)["definitions"],
                       "#{slug}#definition-intimate-partner-violence-domestic-violence-ipv-dv-screening")
    assert_codes_in_order(screening, %w[T74.11XA Z91.410].map { |value| code(EDUCATION, value) })
    assert_includes screening["codes"], code("SNOMED", "413457006"), "#{slug}: SNOMED keeps its own label"
  end

  def test_quoted_education_strings_and_education_topics_are_not_codes
    offenders = all_clauses.flat_map do |c|
      (code_values(c) & %w[AOD-BNI AOD-TX TO- DV-]).map { |value| "#{c['id']}: #{value}" }
    end
    assert_empty offenders, "patient education topics and quoted strings hold no digit and are not codes"
  end

  # --- Amendment, round 4 ---------------------------------------------------
  #
  # R:3011 prints `F10.220-F10.29` (R:3003 prints the same span with `through`): a hyphenated
  # token is one code only in the LOINC shape; any other code-shaped `X-Y` is a range.

  LOINC_SHAPE = /\A\d+-\d\z/

  def test_only_loinc_shaped_codes_contain_a_hyphen
    offenders = all_clauses.flat_map do |c|
      code_values(c).reject { |value| value.match?(LOINC_SHAPE) }.select { |value| value.include?("-") }
                    .map { |value| "#{c['id']}: #{value}" }
    end
    assert_empty offenders, "a hyphenated code that is not LOINC-shaped is a range"

    loinc = all_clauses.flat_map { |c| c["codes"] }.select { |entry| entry["code"] == "17855-8" }
    refute_empty loinc, "LOINC 17855-8 is recorded as one code"
    loinc.each { |entry| assert_nil entry["through"], "17855-8 is LOINC-shaped: one code, not a range" }
  end
end
