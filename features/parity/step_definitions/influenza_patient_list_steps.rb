# frozen_string_literal: true

# Influenza patient list steps (rook#275): CRS 26.0 §2.3.1.7. Assertions go
# through Rook::Crs::NationalGpraReport (INFLUENZA_PATIENT_LISTS,
# #patient_list, #on_patient_list?, #influenza_undetermined_list) via the
# ParityDriver helpers (World) from parity_steps.rb.

# Rate label => [ influenza_results index, "with" list, "without" list ].
INFLUENZA_LIST_STRATA = {
  "Influenza 6 months-17" => [
    0,
    "influenza 6 months-17 with vaccination, contraindication or NMI refusal",
    "influenza 6 months-17 without vaccination, contraindication or NMI refusal"
  ],
  "Influenza 18+" => [
    1,
    "influenza 18+ with vaccination, contraindication or NMI refusal",
    "influenza 18+ without vaccination, contraindication or NMI refusal"
  ]
}.freeze

INFLUENZA_LIST_CANNOT_DETERMINE =
  "cannot determine whether an influenza vaccine, contraindication or NMI refusal was documented"

module InfluenzaPatientListDriver
  def influenza_list_names
    Rook::Crs::NationalGpraReport::INFLUENZA_PATIENT_LISTS
  end

  def influenza_lists_on(patient)
    influenza_list_names.select { |name| report.on_patient_list?(patient, name) }
  end
end

World(InfluenzaPatientListDriver)

Then(/^each influenza "with" list's count equals its rate's numerator$/) do
  INFLUENZA_LIST_STRATA.each do |label, (index, with_list, _without_list)|
    numerator = report.influenza_results.fetch(index).numerator
    actual = report.patient_list(with_list).size
    parity_assert(actual == numerator,
      "expected #{with_list.inspect} to list #{numerator} patient(s) (the #{label} numerator), got #{actual}")
  end
end

Then(/^each influenza "without" list's count equals its rate's denominator minus numerator$/) do
  INFLUENZA_LIST_STRATA.each do |label, (index, _with_list, without_list)|
    result = report.influenza_results.fetch(index)
    undetermined = report.influenza_undetermined_list(label).size
    expected = result.denominator - result.numerator
    actual = report.patient_list(without_list).size
    parity_assert(undetermined.zero?, "expected no undetermined #{label} patient, got #{undetermined}")
    parity_assert(actual == expected,
      "expected #{without_list.inspect} to list #{expected} patient(s) " \
      "(the #{label} denominator minus numerator), got #{actual}")
  end
end

Then(/^the "([^"]*)" patient list is "([^"]*)"$/) do |list, patients|
  expected = patients.split(",").map(&:strip)
  actual = report.patient_list(list).map(&:id)
  parity_assert(actual == expected, "expected the #{list.inspect} patient list to be #{expected}, got #{actual}")
end

Then(/^"([^"]*)" is on no influenza "without" list$/) do |patient|
  on = influenza_lists_on(patient).select { |name| name.include?(" without ") }
  parity_assert(on.empty?, "expected #{patient} on no influenza \"without\" list, found on #{on}")
end

Then(/^"([^"]*)" is on no influenza "(6 months-17|18\+)" list$/) do |patient, stratum|
  on = influenza_lists_on(patient).select { |name| name.start_with?("influenza #{stratum} ") }
  parity_assert(on.empty?, "expected #{patient} on no influenza #{stratum} list, found on #{on}")
end

Then(/^"([^"]*)" is in the "([^"]*)" undetermined section with the gap reason$/) do |patient, label|
  index, = INFLUENZA_LIST_STRATA.fetch(label) { raise "unknown influenza measure label #{label.inspect}" }
  entry = report.influenza_undetermined_list(label).find { |gap| gap.patient.id == patient }
  parity_assert(entry, "expected #{patient} in the #{label.inspect} undetermined section")
  rate_gap = report.influenza_results.fetch(index).care_gaps.find { |gap| gap.patient.id == patient }
  parity_assert(entry.reason.include?(INFLUENZA_LIST_CANNOT_DETERMINE),
    "expected the undetermined reason to say Rook cannot determine the answer, got #{entry.reason.inspect}")
  parity_assert(rate_gap && entry.reason == rate_gap.reason,
    "expected the undetermined reason to be the #{label.inspect} gap reason, got #{entry.reason.inspect}")
end
