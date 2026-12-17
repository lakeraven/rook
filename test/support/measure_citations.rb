# frozen_string_literal: true

require "json"
require "rook"

# Shared spec helpers for rook#235: measure classes cite CRS definition clause ids, and a
# citation lint checks them against the definitions as data (ADR 0004).
#
# Used by test/definitions/citation_lint_test.rb, test/crs/measure_citations_test.rb,
# test/definitions/dossier_citations_test.rb and features/definitions. Nothing here depends on
# Minitest or Cucumber. All data is synthetic.
module MeasureCitationsSpec
  REPO_ROOT = File.expand_path("../..", __dir__).freeze
  DEFINITIONS_ROOT = File.join(REPO_ROOT, "definitions").freeze
  PROGRAM = "ihs-crs"
  RELEASE = "26.0"
  RELEASE_JSON = File.join(DEFINITIONS_ROOT, PROGRAM, "#{RELEASE}.json").freeze
  DOSSIER_DIR = File.join(REPO_ROOT, "docs/measures").freeze

  # Hand-written fixture definition sets: <root>/fixture-crs/1.0.json (release A) and 2.0.json
  # (release B). B differs from A in numerator-1's codes, numerator-2's text, numerator-3's
  # marker, definition-taxonomy's taxonomies, definition-multi's text and codes, and
  # definition-moved's section, page and pdf_page; B drops definition-removed. Every other clause
  # (denominator-1, national-reporting, target, patient-list-1, note-1 and the population
  # criterion fixture-populations#criterion-1.2.3-1) is identical in both.
  FIXTURE_ROOT = File.expand_path("../fixtures/definitions/citation_lint", __dir__).freeze
  FIXTURE_PROGRAM = "fixture-crs"
  RELEASE_A = "1.0"
  RELEASE_B = "2.0"

  # `<slug>#<part>`: the slug is hyphen-separated alphanumeric runs; the part may also separate
  # its runs with single dots, as population criteria do (`populations#criterion-1.2.3.1-1`).
  CLAUSE_ID = /\A[a-z0-9]+(-[a-z0-9]+)*#[a-z0-9]+([.-][a-z0-9]+)*\z/
  BACKTICKED_CLAUSE_ID = /`([a-z0-9]+(?:-[a-z0-9]+)*#[a-z0-9]+(?:[.-][a-z0-9]+)*)`/

  MEASURE_CLASS_NAMES = %w[
    ControllingHighBloodPressure DentalAccess DentalSealants DepressionScreening
    GoodGlycemicControl InfluenzaImmunization PoorGlycemicControl TopicalFluoride
  ].freeze

  # The population criteria every measure class encodes through `user_population?`: User
  # Population, National GPRA/GPRAMA Reporting (visit window, alive, beneficiary 01, GPRA
  # community).
  USER_POPULATION_CRITERIA = %w[
    populations#criterion-1.2.3.1-1 populations#criterion-1.2.3.1-2
    populations#criterion-1.2.3.1-3 populations#criterion-1.2.3.1-4
  ].freeze
  # Age as of the beginning of the Report Period.
  AGE_AT_PERIOD_START = "populations#criterion-1.2.1-2"
  AGE_AT_PERIOD_START_CLASSES = %w[DepressionScreening DentalSealants TopicalFluoride InfluenzaImmunization].freeze

  # The clause ids each real measure class must declare against release 26.0 (at least these).
  TOPIC_CITATIONS = {
    "PoorGlycemicControl" => %w[
      diabetes-glycemic-control#denominator-1 diabetes-glycemic-control#numerator-2
      diabetes-glycemic-control#definition-diabetes diabetes-glycemic-control#definition-a1c
    ],
    "GoodGlycemicControl" => %w[
      diabetes-glycemic-control#denominator-1 diabetes-glycemic-control#numerator-4
      diabetes-glycemic-control#definition-diabetes diabetes-glycemic-control#definition-a1c
    ],
    "ControllingHighBloodPressure" => %w[
      controlling-high-blood-pressure-million-hearts#denominator-1
      controlling-high-blood-pressure-million-hearts#numerator-1
      controlling-high-blood-pressure-million-hearts#definition-age
      controlling-high-blood-pressure-million-hearts#definition-hypertension
      controlling-high-blood-pressure-million-hearts#definition-esrd
      controlling-high-blood-pressure-million-hearts#definition-pregnancy-definition
      controlling-high-blood-pressure-million-hearts#definition-bp-values
    ],
    "DepressionScreening" => %w[
      depression-screening#denominator-3 depression-screening#denominator-4 depression-screening#numerator-1
      depression-screening#definition-depression-screening depression-screening#definition-mood-disorders
    ],
    "DentalAccess" => %w[
      access-to-dental-services#denominator-1 access-to-dental-services#numerator-1
      access-to-dental-services#definition-documented-dental-visit
    ],
    "DentalSealants" => %w[
      dental-sealants#denominator-1 dental-sealants#numerator-1 dental-sealants#definition-intact-dental-sealant
    ],
    "TopicalFluoride" => %w[
      topical-fluoride#denominator-1 topical-fluoride#numerator-1
      topical-fluoride#definition-topical-fluoride-application
    ],
    "InfluenzaImmunization" => %w[
      influenza#denominator-3 influenza#denominator-4 influenza#denominator-5 influenza#numerator-1
      influenza#definition-influenza-vaccine influenza#definition-contraindication-to-influenza-vaccine
    ]
  }.freeze

  REAL_CITATIONS = TOPIC_CITATIONS.to_h do |name, clause_ids|
    population = USER_POPULATION_CRITERIA
    population += [ AGE_AT_PERIOD_START ] if AGE_AT_PERIOD_START_CLASSES.include?(name)
    [ name, (clause_ids + population).freeze ]
  end.freeze

  CLAUSE_LISTS = %w[denominators numerators definitions patient_lists notes].freeze
  SINGLE_CLAUSES = %w[national_reporting target].freeze

  module_function

  def load_release(path) = JSON.parse(File.read(path, encoding: "UTF-8"))

  def fixture_release_path(release) = File.join(FIXTURE_ROOT, FIXTURE_PROGRAM, "#{release}.json")

  # Every clause of a `release` file, keyed by id.
  def clauses(release_data)
    found = Array(release_data["topics"]).flat_map do |topic|
      SINGLE_CLAUSES.filter_map { |key| topic[key] } + CLAUSE_LISTS.flat_map { |key| Array(topic[key]) }
    end
    found += Array(release_data.dig("populations", "criteria"))
    found.to_h { |clause| [ clause["id"], clause ] }
  end

  def clause_ids(path) = clauses(load_release(path)).keys

  # Top-level dossiers only (docs/measures/*.md; evidence/ is not a dossier).
  def dossiers = Dir.glob(File.join(DOSSIER_DIR, "*.md")).sort

  def backticked_clause_ids(path) = File.read(path, encoding: "UTF-8").scan(BACKTICKED_CLAUSE_ID).flatten.uniq

  # The code under test loads lazily, so a missing piece fails the tests that need it by name.
  def api_load_problem
    return "Rook::MeasureDefinition.implements is not defined" unless Rook::MeasureDefinition.respond_to?(:implements)
    return "Rook::MeasureDefinition.citations is not defined" unless Rook::MeasureDefinition.respond_to?(:citations)
    return "Rook::Crs::Measures.measure_classes is not defined" unless Rook::Crs::Measures.respond_to?(:measure_classes)
    return "Rook::Definitions::CitationLint is not defined" unless defined?(Rook::Definitions::CitationLint)

    nil
  end

  def lint(program: FIXTURE_PROGRAM, root: FIXTURE_ROOT, pinned: nil)
    if pinned.nil?
      Rook::Definitions::CitationLint.new(program: program, root: root)
    else
      Rook::Definitions::CitationLint.new(program: program, root: root, pinned: pinned)
    end
  end

  def describe(findings) = findings.map { |f| "  #{f.message}" }.join("\n")
end

# Named synthetic measure classes for the citation lint specs. They live here, never in
# Rook::Crs::Measures, and are built on first use: `CitationLintFixtures[:MissingClause]`. A class
# is declared fully before it is named, so a missing `implements` leaves no half-built constant.
module CitationLintFixtures
  A = MeasureCitationsSpec::RELEASE_A
  B = MeasureCitationsSpec::RELEASE_B
  F = "fixture-measure"

  DECLARATIONS = {
    Undeclared: [],
    MissingClause: [ [ "diabetes-glycemic-control#numerator-9", "26.0" ] ],
    RealCited: [ [ "diabetes-glycemic-control#numerator-2", "26.0" ] ],
    ChangedCodes: [ [ "#{F}#numerator-1", A ] ],
    ChangedText: [ [ "#{F}#numerator-2", A ] ],
    ChangedMarker: [ [ "#{F}#numerator-3", A ] ],
    ChangedTaxonomies: [ [ "#{F}#definition-taxonomy", A ] ],
    ChangedSeveral: [ [ "#{F}#definition-multi", A ] ],
    MovedOnly: [ [ "#{F}#definition-moved", A ] ],
    Unchanged: [ [ "#{F}#denominator-1", A ] ],
    RemovedInPinned: [ [ "#{F}#definition-removed", A ] ],
    FixtureMissingClause: [ [ "#{F}#numerator-9", A ] ],
    MissingRelease: [ [ "#{F}#numerator-1", "1.5" ] ],
    NewerThanPinned: [ [ "#{F}#numerator-1", B ] ],
    TenRelease: [ [ "#{F}#numerator-1", "10.0" ] ],
    EveryLocation: [
      [ "#{F}#national-reporting", A ], [ "#{F}#target", A ], [ "#{F}#patient-list-1", A ],
      [ "#{F}#note-1", A ], [ "fixture-populations#criterion-1.2.3-1", A ]
    ],
    Tangled: [ [ "#{F}#numerator-1", A ], [ "#{F}#numerator-9", A ], [ "#{F}#definition-removed", A ] ]
  }.freeze

  def self.[](name)
    return const_get(name, false) if const_defined?(name, false)

    declarations = DECLARATIONS.fetch(name)
    klass = Class.new(Rook::MeasureDefinition)
    declarations.each { |clause_id, release| klass.implements(clause_id, release: release) }
    const_set(name, klass)
  end

  def self.all = DECLARATIONS.keys.map { |name| self[name] }
end
