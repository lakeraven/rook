# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/fileman_seeder"

# The parity seeder (rook#142) seeds the RPMS twin through rpms-rpc's
# symbolic APIs over stock RPCs — Registration.register (AGG), Encounter.save
# (BEHOENPC SAVE), Problem.add (BGOPROB SET) and DDR reads — and through
# nothing else. Lakeraven authors no M and the harness runs no direct-mode M.
#
# These tests run without a twin. The rpms-rpc module boundary is stubbed
# (ParityHarness::RpcDoubles), not the wire; the live round trip is
# crs_twin_smoke_test.rb.
class FilemanSeederTest < Minitest::Test
  include ParityHarness::RpcDoubles

  SUPPORT_DIR = File.expand_path("../../features/parity/support", __dir__)
  SEEDER = ParityHarness::FilemanSeeder
  REJECTED = ParityHarness::FilemanSeeder::SeedRejected

  def twin = (@twin ||= FakeTwin.new)
  def seeder = (@seeder ||= SEEDER.new(twin))

  def stubbed(answers = {}, &) = ParityHarness::RpcDoubles.with_rpc_stubs(twin, answers, &)

  # -- no direct-mode M --------------------------------------------------------

  def test_the_harness_ships_no_m_and_the_twin_client_cannot_run_or_install_any
    refute Dir.exist?(File.join(SUPPORT_DIR, "m")), "features/parity/support/m must be gone: the harness authors no M"

    %i[install_routine run_direct run_entry probe].each do |m|
      refute ParityHarness::CrsTwin.method_defined?(m) || ParityHarness::CrsTwin.private_method_defined?(m),
        "CrsTwin##{m} is a direct-mode M path; #142 allows none"
    end
    refute SEEDER.const_defined?(:STOCK_ENTRY_POINTS), "no M entry-point allowlist: the seeder names RPCs, not ^ROUTINEs"
    refute SEEDER.method_defined?(:problem_list_hit?), "$$PLTAXNDR^BGPXDU micro-parity is replaced by report-level parity (rook#146)"
  end

  def test_the_support_sources_carry_no_direct_mode_m
    Dir[File.join(SUPPORT_DIR, "*.rb")].each do |path|
      source = File.read(path).gsub(/^\s*#.*$/, "")
      [ /yottadb/i, /\^DIE\b/, /\^DIC\b/, /\^DIQ\b/, /\^XLFDT/, /\^BGPXDU/, /IO\.popen/, /\bHALT\b/, /ydb_gbldir/ ].each do |m_sign|
        refute_match m_sign, source, "#{File.basename(path)} still carries direct-mode M (#{m_sign.source})"
      end
    end
  end

  # -- seed_patient: Registration.register as the registration persona ---------

  def test_seed_patient_registers_through_agg_as_the_registration_persona_with_the_bmx_lookup
    dfn = stubbed { seeder.seed_patient(id: "T1", sex: "F", dob: Date.new(1975, 7, 1), community: "EXAMPLE TOWN") }

    assert_equal FIRST_DFN, dfn
    registers = twin.calls_to(:register)
    assert_equal 1, registers.size, "exactly one Registration.register per seeded patient"
    assert_equal :registration, registers.first.persona,
      "registration runs inside twin.as_registration (PREG123 over CIA, duplicate lookup over BMX)"

    attrs = registers.first.args.first
    assert_equal "ZZROOKPARITY,T1", attrs[:name]
    assert_equal "F", attrs[:sex]
    assert_equal Date.new(1975, 7, 1), attrs[:dob], "dob crosses as a Date; rpms-rpc formats it"
    assert_equal 1, attrs[:classification].to_i, "beneficiary 01 is sent as the BENEFICIARY IEN in classification:"
    assert_equal 12, attrs[:community_ien].to_i, "community goes by COMMUNITY IEN"
    assert_equal :birth, attrs[:community_since]
  end

  def test_seed_patient_resolves_beneficiary_and_community_through_rpms_rpc_reads_before_registering
    stubbed { seeder.seed_patient(id: "T2", sex: "M", dob: Date.new(1970, 7, 1), community: "EXAMPLE TOWN") }

    reads = twin.calls.select { |c| %i[list_all lister gets_entry].include?(c.api) }
    files = reads.map { |c| c.kwargs[:file].to_s }
    assert_includes files, "9999999.25", "the beneficiary code is looked up in BENEFICIARY (#9999999.25)"
    assert_includes files, "9999999.05", "the community is looked up in COMMUNITY (#9999999.05)"
    assert_operator twin.calls.index { |c| c.api == :register }, :>, twin.calls.rindex { |c| %i[list_all lister].include?(c.api) },
      "lookups come before the add"
    assert reads.all? { |c| c.persona == :registration }, "registration reads run as the registration persona"
  end

  def test_seed_patient_without_a_community_sends_none
    stubbed { seeder.seed_patient(id: "T3", sex: "F", dob: Date.new(1980, 1, 2)) }

    attrs = twin.calls_to(:register).first.args.first
    refute attrs.key?(:community_ien)
    refute attrs.key?(:community_since)
    refute attrs.key?(:community), "free-text community: is unfiled by AG; the seeder never sends it"
  end

  def test_an_unknown_community_raises_seed_rejected_and_registers_nothing
    error = stubbed do
      assert_raises(REJECTED) { seeder.seed_patient(id: "T4", sex: "F", dob: Date.new(1980, 1, 2), community: "NO SUCH PLACE") }
    end

    assert_match(/NO SUCH PLACE/, error.message)
    assert_empty twin.calls_to(:register), "a failed lookup files nothing"
  end

  def test_an_unknown_beneficiary_code_raises_seed_rejected_and_registers_nothing
    stubbed do
      assert_raises(REJECTED) { seeder.seed_patient(id: "T5", sex: "F", dob: Date.new(1980, 1, 2), beneficiary: "42") }
    end

    assert_empty twin.calls_to(:register)
  end

  def test_a_registration_refusal_raises_seed_rejected_naming_the_reason
    refusal = { success: false, error: :duplicate_identity, candidate_dfns: [ 9 ],
                message: "AG found a patient with this name and date of birth" }

    error = stubbed(register: ->(_attrs) { refusal }) do
      assert_raises(REJECTED) { seeder.seed_patient(id: "T6", sex: "F", dob: Date.new(1980, 1, 2)) }
    end

    assert_match(/duplicate_identity/, error.message)
    assert_match(/name and date of birth/, error.message)
  end

  # Why allow_duplicate: true is sent. Harness patients share the ZZROOKPARITY
  # surname and, by the vocabulary's age rule, a birth date, so AG's name/DOB
  # lookup reports every later one as a duplicate candidate; the override is
  # needed, and the vocabulary cannot give each patient a distinct DOB. It is
  # permitted on ONE condition: the harness does its own identity review first
  # — an exact-name lookup in PATIENT (#2) through rpms-rpc, before the add —
  # so re-seeding an id that is already on the twin is refused by the harness,
  # not waved through by AG. The match is exact: list_all(part:
  # "ZZROOKPARITY,T1") also answers ZZROOKPARITY,T10.
  def test_seed_patient_checks_the_exact_name_on_the_twin_before_allowing_the_duplicate_override
    stubbed { seeder.seed_patient(id: "T1", sex: "F", dob: Date.new(1975, 7, 1)) }

    name_reads = twin.calls.select { |c| %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "2" }
    refute_empty name_reads, "the exact name is looked up in PATIENT (#2) before the add"
    assert_operator twin.calls.index(name_reads.last), :<, twin.calls.index(twin.calls_to(:register).first)
    attrs = twin.calls_to(:register).first.args.first
    assert_equal true, attrs[:allow_duplicate], "after the harness's own exact-name review, AG's surname/DOB candidates are overridden"
    refute attrs.key?(:reviewed_dfns), "the review is the exact-name check, not a DFN list"
  end

  def test_an_id_already_on_the_twin_is_rejected_and_not_registered_again
    error = stubbed do
      assert_raises(REJECTED) { seeder.seed_patient(id: "T10", sex: "F", dob: Date.new(1975, 7, 1)) }
    end

    assert_match(/ZZROOKPARITY,T10/, error.message)
    assert_empty twin.calls_to(:register), "a chart already exists for this id: the harness files no second one"
  end

  def test_the_same_id_cannot_be_seeded_twice
    stubbed do
      seeder.seed_patient(id: "T1", sex: "F", dob: Date.new(1975, 7, 1))
      assert_raises(REJECTED) { seeder.seed_patient(id: "T1", sex: "F", dob: Date.new(1975, 7, 1)) }
    end

    assert_equal 1, twin.calls_to(:register).size
  end

  # AG files PATIENT .01 stripped and upper-cased, and rpms-rpc sends the name
  # that way, so an id with case or whitespace would pass the exact-name check
  # ("ZZROOKPARITY,t10" is not on file) and then file a second chart as
  # ZZROOKPARITY,T10 under the duplicate override. The id is therefore refused
  # unless it is already in the form AG files: upper-case letters and digits,
  # with single hyphens between runs of them (the parity features name
  # patients H-BASE, H-PREG, D-12; a hyphen survives strip/upcase and is legal
  # in a .01). So /\A[A-Z0-9]+(-[A-Z0-9]+)*\z/.
  def test_an_id_that_is_not_upper_case_alphanumeric_with_inner_hyphens_is_refused_before_anything_is_sent
    stubbed do
      [ "t10", "T 1", " T1", "", "-T1", "T1-", "T--1", "h-base" ].each do |id|
        assert_raises(REJECTED, "id #{id.inspect} must be refused") do
          seeder.seed_patient(id: id, sex: "F", dob: Date.new(1975, 7, 1))
        end
      end
    end

    assert_empty twin.calls, "a malformed id is refused before any read or write"
  end

  def test_a_hyphenated_upper_case_id_is_accepted
    stubbed do
      seeder.seed_patient(id: "H-BASE", sex: "F", dob: Date.new(1975, 7, 1))
      seeder.seed_patient(id: "D-12", sex: "M", dob: Date.new(1975, 7, 1))
    end

    assert_equal [ "ZZROOKPARITY,H-BASE", "ZZROOKPARITY,D-12" ], twin.calls_to(:register).map { |c| c.args.first[:name] }
  end

  def test_no_registration_reply_is_a_rejection_not_a_seed
    stubbed(register: ->(_attrs) { }) do
      assert_raises(REJECTED) { seeder.seed_patient(id: "T7", sex: "F", dob: Date.new(1980, 1, 2)) }
    end
  end

  # -- seed_visit: Encounter.save as the provider at the clinic's location -----

  def test_seed_visit_saves_an_encounter_as_the_provider_at_the_location_with_the_clinic_stop
    visit = stubbed do
      dfn = seeder.seed_patient(id: "V1", sex: "F", dob: Date.new(1975, 7, 1))
      seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), service_category: "A", clinic: "01")
    end

    assert_equal FIRST_VISIT, visit
    saves = twin.calls_to(:save)
    assert_equal 1, saves.size, "exactly one Encounter.save (BEHOENPC SAVE) per seeded visit"
    save = saves.first
    assert_equal :provider, save.persona, "clinical writes run inside twin.as_provider (PROV123)"
    assert_equal FIRST_DFN, save.args.first.to_i
    assert_equal 3, save.kwargs[:location_ien].to_i, "clinic 01 is stop ien 5; location 3 is the CLINIC carrying it (location 2 is a ward)"
    assert_equal "A", save.kwargs[:service_category]
    assert_equal PROVIDER_DUZ, save.kwargs[:provider_duz].to_i, "the provider on the visit is the signed-on provider persona"
    assert_equal Date.new(2025, 6, 10), seed_date(save.kwargs[:datetime])
    assert_empty Array(save.kwargs[:diagnoses]), "a bare visit carries no POV; seed_pov adds one"
  end

  def test_a_clinic_code_with_no_location_raises_and_saves_nothing
    error = stubbed do
      dfn = seeder.seed_patient(id: "V2", sex: "F", dob: Date.new(1975, 7, 1))
      assert_raises(REJECTED) { seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "99") }
    end

    assert_match(/99/, error.message)
    assert_empty twin.calls_to(:save), "the harness does not create locations and files no visit without one"
  end

  def test_a_clinic_stop_no_location_points_at_raises_and_saves_nothing
    # stop 56 exists (DENTAL) but suppose no location carries it
    without_dental = ParityHarness::RpcDoubles.fileman.tap { |fm| fm["44"].delete("4") }
    stubbed(list_all: ParityHarness::RpcDoubles.default_list_all(without_dental),
            lister: ParityHarness::RpcDoubles.default_lister(without_dental)) do
      assert_raises(REJECTED) { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "56") }
    end

    assert_empty twin.calls_to(:save)
  end

  # A HOSPITAL LOCATION can be inactivated (2505 INACTIVATE DATE) and later
  # reactivated (2506 REACTIVATE DATE). The stock rule, BSDU.m:111 on the
  # pinned build (active on DATE?): 2505 blank → active; 2505 after DATE →
  # active (a scheduled inactivation); 2506 blank → inactive; 2506 not after
  # DATE → active again; otherwise inactive. The seeder applies it on the
  # visit's date — the day the visit is filed at the clinic — so the read
  # must carry both fields.
  def test_the_location_read_carries_the_type_and_the_inactivation_and_reactivation_dates
    stubbed { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01") }

    reads = twin.calls.select { |c| %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "44" }
    refute_empty reads
    fields = reads.first.kwargs[:fields].to_s.split(";").map { |f| f.sub(/[IE]+\z/, "") }
    assert_equal "@", fields.first
    %w[2 8 2505 2506].each { |f| assert_includes fields, f, "the #44 read must ask for field #{f}" }
  end

  # BSDU.m:110 first: a HOSPITAL LOCATION whose TYPE (#44 field 2) is not C
  # (CLINIC) is never an active clinic, whatever its stop code (BSDCLA.m:14
  # screens the same way). A ward carrying the requested stop ahead of the
  # clinic in IEN order must not take the visit.
  def test_a_non_clinic_location_carrying_the_stop_is_skipped_for_the_clinic
    stubbed { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01") }

    assert_equal 3, twin.calls_to(:save).first.kwargs[:location_ien].to_i,
      "location 2 (TYPE W) carries stop 01 and sorts first; the visit belongs at location 3 (TYPE C)"
  end

  def test_a_stop_whose_only_locations_are_not_clinics_raises_and_saves_nothing
    error = stubbed do
      assert_raises(REJECTED) { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "44") }
    end

    assert_match(/44/, error.message)
    assert_empty twin.calls_to(:save), "a ward (W) and a module (M) carry stop 44; neither is a clinic"
  end

  def test_an_inactivated_location_is_skipped_for_the_active_one_with_the_same_stop
    stubbed { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "77") }

    assert_equal 7, twin.calls_to(:save).first.kwargs[:location_ien].to_i,
      "location 6 (stop 77) was inactivated 2024-01-01 with no reactivation; location 7 carries the same stop and is active"
  end

  def test_a_reactivated_location_is_used
    stubbed { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "88") }

    assert_equal 8, twin.calls_to(:save).first.kwargs[:location_ien].to_i,
      "inactivated 2023-01-01, reactivated 2024-06-01: active again on the visit's date"
  end

  def test_a_location_with_a_future_inactivation_is_used
    stubbed { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "66") }

    assert_equal 9, twin.calls_to(:save).first.kwargs[:location_ien].to_i,
      "2505 = 2026-12-31 is a scheduled inactivation; the clinic is active on the visit's date"
  end

  def test_a_stop_whose_only_location_is_inactivated_raises_and_saves_nothing
    error = stubbed do
      assert_raises(REJECTED) { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "55") }
    end

    assert_match(/55/, error.message)
    assert_empty twin.calls_to(:save)
  end

  def test_an_encounter_refusal_raises_seed_rejected
    refused = { success: false, error: :refused, raw: "-1^Visit not created", may_have_filed: false, visit_ien: nil, diagnoses: [] }
    error = stubbed(save: ->(*_, **_) { refused }) do
      assert_raises(REJECTED) { seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01") }
    end

    assert_match(/refused/, error.message)
    assert_match(/Visit not created/, error.message)
  end

  # -- seed_pov: the diagnosis on the visit, and the problem it was linked to --

  def test_seed_pov_saves_the_diagnosis_on_the_seeded_visit_and_reports_the_linked_problem
    pov = stubbed do
      dfn = seeder.seed_patient(id: "P1", sex: "F", dob: Date.new(1975, 7, 1))
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "01")
      seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "E11.9", snomed_ct: "44054006")
    end

    assert_kind_of Hash, pov, "a POV seeded through BEHOENPC SAVE is a V POV AND a problem-list entry; both are reported"
    assert_equal FIRST_POV, pov[:ien]
    assert_equal FIRST_PROBLEM, pov[:problem_ien], "the problem BEHOENPC linked is reported, not hidden"

    bare, with_pov = twin.calls_to(:save)
    assert_equal :provider, with_pov.persona
    assert_equal bare.kwargs[:location_ien], with_pov.kwargs[:location_ien], "the POV lands on the visit seeded, same location"
    assert_equal seed_date(bare.kwargs[:datetime]), seed_date(with_pov.kwargs[:datetime]), "same date"
    assert_equal bare.kwargs[:service_category], with_pov.kwargs[:service_category]
    assert_equal PROVIDER_DUZ, with_pov.kwargs[:provider_duz].to_i

    diagnoses = with_pov.kwargs[:diagnoses]
    assert_equal 1, diagnoses.size
    assert_equal "E11.9", diagnoses.first[:icd]
    assert_equal "44054006", diagnoses.first[:snomed], "BEHOENPC subscripts on the SNOMED concept; it is required"
    assert_equal true, diagnoses.first[:primary]
    refute_empty diagnoses.first[:narrative].to_s
    assert_empty twin.calls_to(:add), "the problem comes from BEHOENPC's own PROBLST, not from a second write"
  end

  def test_seed_pov_on_a_visit_the_seeder_did_not_seed_raises_before_sending
    stubbed do
      assert_raises(REJECTED, ArgumentError) { seeder.seed_pov(visit_ien: 4242, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006") }
    end

    assert_empty twin.calls_to(:save)
  end

  def test_seed_pov_snomed_ct_must_match_rpms_pattern_before_any_rpc
    bad_values = [ nil, "", 4_405_4006, "04054006", "12345", "44054006X" ]
    stubbed do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      bad_values.each do |snomed_ct|
        pov_saves_before = twin.calls_to(:save).count { |c| Array(c.kwargs[:diagnoses]).any? }
        assert_raises(ArgumentError, "snomed_ct #{snomed_ct.inspect} must be refused before BEHOENPC SAVE") do
          seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: snomed_ct)
        end
        pov_saves_after = twin.calls_to(:save).count { |c| Array(c.kwargs[:diagnoses]).any? }
        assert_equal pov_saves_before, pov_saves_after,
          "snomed_ct #{snomed_ct.inspect} must send no POV RPC after validation"
      end
    end
  end

  # BEHOENPC SAVE derives the ICD from the SNOMED concept and ignores the code
  # sent (ZZZ.99 with the diabetes concept files a POV as E11.9), so a check
  # after the save is too late: the code is looked up in ICD DIAGNOSIS (#80)
  # through rpms-rpc before anything is sent, and it must match EXACTLY —
  # list_all(file: "80", part: "ZZZ.99") answers ZZZ.999.
  def test_an_unknown_icd_code_is_rejected_before_any_pov_is_sent
    error = stubbed do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) { seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "ZZZ.99", snomed_ct: "44054006") }
    end

    assert_match(/ZZZ\.99/, error.message)
    icd_reads = twin.calls.select { |c| %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "80" }
    refute_empty icd_reads, "the ICD code is looked up in ICD DIAGNOSIS (#80) through rpms-rpc"
    assert icd_reads.all? { |c| c.persona == :provider }
    pov_saves = twin.calls_to(:save).select { |c| Array(c.kwargs[:diagnoses]).any? }
    assert_empty pov_saves, "no POV save is sent for a code not on file — ZZZ.999 is not ZZZ.99"
    assert_empty twin.calls_to(:add)
  end

  def test_a_known_icd_code_passes_the_exact_match_and_is_sent_once
    stubbed do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006")
    end

    pov_saves = twin.calls_to(:save).select { |c| Array(c.kwargs[:diagnoses]).any? }
    assert_equal 1, pov_saves.size
    assert_equal "E11.9", pov_saves.first.kwargs[:diagnoses].first[:icd]
  end

  def test_a_pov_the_server_refuses_raises_seed_rejected_and_sends_nothing_further
    answers = Hash.new(0)
    save = lambda do |dfn, diagnoses: [], **kw|
      if diagnoses.empty?
        ParityHarness::RpcDoubles.default_save({ visit: FIRST_VISIT, pov: FIRST_POV, problem: FIRST_PROBLEM }).call(dfn, diagnoses: [], **kw)
      else
        answers[:refused] += 1
        { success: false, error: :refused, raw: "-1^Visit is locked", may_have_filed: false,
          visit_ien: FIRST_VISIT, diagnoses: [], not_filed: diagnoses }
      end
    end

    error = stubbed(save: save) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) { seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006") }
    end

    assert_match(/Visit is locked/, error.message)
    assert_equal 1, answers[:refused]
    assert_empty twin.calls_to(:add)
    assert_equal 2, twin.calls_to(:save).size, "no retry, no fallback write"
  end

  # BEHOENPC SAVE finds the visit by location, date and category; a save that
  # answers another visit than the one named landed the POV elsewhere.
  def test_a_pov_saved_onto_another_visit_than_named_is_a_rejection
    elsewhere = lambda do |_dfn, diagnoses: [], **_|
      visit = diagnoses.empty? ? FIRST_VISIT : 999
      { success: true, raw: "0", visit_ien: visit,
        diagnoses: diagnoses.map { |d| { ien: FIRST_POV, icd: d[:icd], snomed: d[:snomed], problem_ien: FIRST_PROBLEM } } }
    end

    error = stubbed(save: elsewhere) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) { seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006") }
    end

    assert_match(/999/, error.message, "the rejection names the visit the save answered")
    assert_match(/#{FIRST_VISIT}/, error.message, "and the visit asked for")
    assert_empty twin.calls_to(:add)
  end

  # The visit ien crosses the wire as text; the comparison is Integer on both
  # sides, so a padded " 301" is the visit 301 that was asked for.
  def test_the_visit_comparison_is_numeric_on_both_sides
    padded = lambda do |_dfn, diagnoses: [], **_|
      { success: true, raw: "0", visit_ien: diagnoses.empty? ? FIRST_VISIT : " #{FIRST_VISIT}",
        diagnoses: diagnoses.map { |d| { ien: FIRST_POV, icd: d[:icd], snomed: d[:snomed], problem_ien: FIRST_PROBLEM } } }
    end

    pov = stubbed(save: padded) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      seeder.seed_pov(visit_ien: visit.to_s, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006")
    end

    assert_equal FIRST_POV, pov[:ien]
  end

  def test_a_pov_filed_under_another_icd_than_asked_is_a_rejection
    # BEHOENPC files the concept's code; if that is not the code asked for, the
    # seed did not land as specified.
    other_code = lambda do |_dfn, diagnoses: [], **_|
      { success: true, raw: "0", visit_ien: FIRST_VISIT,
        diagnoses: diagnoses.map { |d| { ien: FIRST_POV, icd: "E11.65", snomed: d[:snomed], problem_ien: FIRST_PROBLEM } } }
    end

    error = stubbed(save: other_code) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) { seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006") }
    end

    assert_match(/E11\.65/, error.message, "the rejection names the code that was filed instead")
  end

  def test_a_pov_read_back_with_no_problem_link_is_a_rejection
    unlinked = lambda do |_dfn, diagnoses: [], **_|
      { success: diagnoses.empty?, error: (diagnoses.empty? ? nil : :partial), raw: "0", visit_ien: FIRST_VISIT,
        diagnoses: diagnoses.map { |d| { ien: FIRST_POV, icd: d[:icd], snomed: d[:snomed], problem_ien: nil } } }
    end

    stubbed(save: unlinked) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) { seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006") }
    end
  end

  OTHER_PROBLEM = 9002

  def test_seed_pov_with_problem_ien_matching_the_filed_link_succeeds
    stubbed do |state|
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      problem_ien = seeder.seed_problem(
        dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
      )
      ParityHarness::RpcDoubles.pov_problem_link!(state, problem_ien)
      pov = seeder.seed_pov(
        visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: problem_ien
      )

      assert_equal FIRST_POV, pov[:ien]
      assert_equal problem_ien, pov[:problem_ien]
    end
  end

  def test_seed_pov_accepts_problem_ien_as_an_integer_string_when_it_matches_the_link
    stubbed do |state|
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      ParityHarness::RpcDoubles.pov_problem_link!(state, FIRST_PROBLEM)
      pov = seeder.seed_pov(
        visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: FIRST_PROBLEM.to_s
      )

      assert_equal FIRST_PROBLEM, pov[:problem_ien]
    end
  end

  def test_seed_pov_with_problem_ien_mismatch_raises_seed_rejected_naming_both_iens
    error = stubbed do |state|
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      seeder.seed_problem(
        dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
      )
      ParityHarness::RpcDoubles.pov_problem_link!(state, OTHER_PROBLEM)
      assert_raises(REJECTED) do
        seeder.seed_pov(
          visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: FIRST_PROBLEM
        )
      end
    end

    assert_match(/#{FIRST_PROBLEM}\b/, error.message, "the rejection names the problem asked for")
    assert_match(/#{OTHER_PROBLEM}\b/, error.message, "the rejection names the problem BEHOENPC linked")
    assert_match(/E11\.9/, error.message)
    assert_match(/#{FIRST_VISIT}\b/, error.message)
  end

  def test_seed_pov_non_integer_problem_ien_raises_argument_error_before_pov_save
    bad_values = [ "abc", 1.5, "" ]
    stubbed do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      bad_values.each do |problem_ien|
        pov_saves_before = twin.calls_to(:save).count { |c| Array(c.kwargs[:diagnoses]).any? }
        error = assert_raises(ArgumentError, "problem_ien #{problem_ien.inspect} must be refused before BEHOENPC SAVE") do
          seeder.seed_pov(
            visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: problem_ien
          )
        end
        refute_match(/unknown keyword/i, error.message)
        pov_saves_after = twin.calls_to(:save).count { |c| Array(c.kwargs[:diagnoses]).any? }
        assert_equal pov_saves_before, pov_saves_after,
          "problem_ien #{problem_ien.inspect} must send no POV RPC after validation"
      end
    end
  end

  def test_seed_pov_missing_problem_link_still_wins_when_problem_ien_given
    unlinked = lambda do |_dfn, diagnoses: [], **_|
      { success: diagnoses.empty?, error: (diagnoses.empty? ? nil : :partial), raw: "0", visit_ien: FIRST_VISIT,
        diagnoses: diagnoses.map { |d| { ien: FIRST_POV, icd: d[:icd], snomed: d[:snomed], problem_ien: nil } } }
    end

    error = stubbed(save: unlinked) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) do
        seeder.seed_pov(
          visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006", problem_ien: FIRST_PROBLEM
        )
      end
    end

    assert_match(/has no problem-list link/, error.message)
  end

  # -- seed_problem: Problem.add as the provider, status by name ---------------

  def test_seed_problem_adds_through_bgoprob_set_as_the_provider_with_the_status_by_name
    ien = stubbed do
      seeder.seed_problem(
        dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
        entered: Date.new(2018, 6, 15), onset: Date.new(2018, 6, 15)
      )
    end

    assert_equal FIRST_PROBLEM, ien
    adds = twin.calls_to(:add)
    assert_equal 1, adds.size
    add = adds.first
    assert_equal :provider, add.persona
    assert_equal 7, add.args.first.to_i
    problem = add.args[1]
    assert_kind_of Hash, problem
    assert_equal "44054006", problem[:snomed_ct]
    assert_equal "E11.9", problem[:icd_code]
    assert_equal "Chronic", problem[:status], "status goes by the name BGOPROB SET files; a letter is filed as EPISODIC (rpms-rpc#923)"
    assert_equal DIVISION[:ien], problem[:location_ien].to_i, "the problem is numbered under the provider session's division"
    assert_equal "06/15/2018", problem[:onset_date], "onset crosses as MM/DD/YYYY, as Problem.add takes it"
    refute problem.key?(:problem_number), "RPMS numbers the problem itself"
  end

  def test_seed_problem_without_an_onset_sends_none
    stubbed do
      seeder.seed_problem(dfn: 7, icd_code: "I10", snomed_ct: "38341003", status: "Chronic", entered: Date.new(2019, 1, 1))
    end

    problem = twin.calls_to(:add).first.args[1]
    refute problem.key?(:onset_date)
  end

  def test_seed_problem_with_an_unknown_icd_code_adds_nothing
    error = stubbed do
      assert_raises(REJECTED) do
        seeder.seed_problem(dfn: 7, icd_code: "ZZZ.99", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2019, 1, 1))
      end
    end

    assert_match(/ZZZ\.99/, error.message)
    assert twin.calls.any? { |c| %i[list_all lister].include?(c.api) && c.kwargs[:file].to_s == "80" },
      "the ICD code is checked in ICD DIAGNOSIS (#80) before BGOPROB SET, which files an unresolved code as .01 = -1"
    assert_empty twin.calls_to(:add), "ZZZ.999 on file is not ZZZ.99: nothing is sent"
  end

  def test_a_problem_refusal_raises_seed_rejected_naming_the_reason
    refused = { success: false, ien: nil, raw: "-1049^Location required", error: :refused }
    error = stubbed(add: ->(_dfn, _problem) { refused }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2019, 1, 1))
      end
    end

    assert_match(/-1049|Location required/, error.message)
  end

  # rpms-rpc Problem.add may save an entry yet answer success: false with
  # error :not_filed when BGOPROB SET's own read-back did not verify.
  def test_seed_problem_add_not_filed_with_saved_ien_raises_seed_rejected_and_rolls_back
    reply = { success: false, ien: FIRST_PROBLEM, raw: "0^read-back missed", error: :not_filed }
    error = stubbed(add: ->(_dfn, _problem) { reply }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end

    assert_match(/not_filed/, error.message)
    deletes = twin.calls_to(:delete)
    assert_equal 1, deletes.size, "not_filed with an integer IEN must roll back through Problem.delete"
    assert_equal FIRST_PROBLEM, deletes.first.args[1].to_i
    assert_match(/rolled back|remains on the twin/i, error.message)
  end

  def test_seed_problem_add_not_filed_without_integer_ien_raises_seed_rejected_and_sends_no_delete
    replies = [
      { success: false, ien: nil, raw: "0^not filed", error: :not_filed },
      { success: false, ien: "not-an-ien", raw: "0^not filed", error: :not_filed }
    ]
    replies.each do |reply|
      twin = FakeTwin.new
      local = SEEDER.new(twin)
      ParityHarness::RpcDoubles.with_rpc_stubs(twin, add: ->(_dfn, _problem) { reply }) do
        assert_raises(REJECTED) do
          local.seed_problem(
            dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
          )
        end
      end
      assert_empty twin.calls_to(:delete), "not_filed without an integer IEN has nothing to remove: #{reply.inspect}"
    end
  end

  def test_seed_problem_files_date_entered_and_read_back_matches
    entered = Date.new(2018, 6, 15)
    fm_internal = seeder.fm_date(entered)
    stubbed do |state|
      ien = seeder.seed_problem(
        dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
      )
      assert_equal FIRST_PROBLEM, ien
      filers = twin.calls_to(:filer)
      assert_equal 1, filers.size, "DATE ENTERED must be filed through DDR FILER after Problem.add"
      filer = filers.first
      assert_equal :provider, filer.persona
      assert_equal "EDIT", filer.kwargs.fetch(:mode).to_s
      row = filer.kwargs.fetch(:rows).first
      assert_equal "9000011", row.fetch(:file).to_s
      assert_equal ".08", row.fetch(:field).to_s
      assert_equal "#{ien},", row.fetch(:iens).to_s
      assert_equal fm_internal.to_s, row.fetch(:value).to_s
      stored = state[:fileman].dig("9000011", ien.to_s, ".08")
      assert_equal fm_internal.to_s, stored.to_s
      gets = twin.calls_to(:gets_entry).select { |c| c.kwargs[:file].to_s == "9000011" && c.kwargs[:fields].to_s == ".08" }
      refute_empty gets
      assert gets.all? { |c| c.kwargs.fetch(:flags).to_s.include?("I") },
        "read-back of .08 uses internal form"
    end
  end

  def test_seed_problem_filer_refused_raises_seed_rejected
    refused = { success: false, iens: {}, errors: [ "filer refused" ] }
    error = stubbed(filer: ->(**) { refused }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
    assert_equal 1, twin.calls_to(:add).size, "Problem.add runs before the DATE ENTERED filer"
    assert_equal 1, twin.calls_to(:filer).size
  end

  # DATE ENTERED (.08) internal must match the bare FileMan date DDR FILER filed,
  # not a longer or punctuated string that merely shares the same seven digits.
  def test_seed_problem_date_entered_readback_verifies_exact_bare_fileman_internal
    entered = Date.new(2018, 6, 15)
    bare = seeder.fm_date(entered).to_s
    assert_equal "3180615", bare
    gets = date_entered_internal_gets(bare)
    ien = stubbed(gets_entry: gets) do
      seeder.seed_problem(
        dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
      )
    end
    assert_equal FIRST_PROBLEM, ien
  end

  def test_seed_problem_date_entered_readback_does_not_verify_time_or_junk_after_bare_date
    entered = Date.new(2018, 6, 15)
    %w[3180615XYZ 31806159 3180615.12].each do |internal|
      gets = date_entered_internal_gets(internal)
      local_twin = FakeTwin.new
      local_seeder = SEEDER.new(local_twin)
      error = ParityHarness::RpcDoubles.with_rpc_stubs(local_twin, gets_entry: gets) do
        assert_raises(REJECTED) do
          local_seeder.seed_problem(
            dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
          )
        end
      end
      assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
      assert_match(/2018-06-15/, error.message)
      assert_equal 1, local_twin.calls_to(:delete).size,
        "internal #{internal.inspect} must not verify as DATE ENTERED #{entered.iso8601}"
    end
  end

  def test_seed_problem_entered_readback_mismatch_raises_seed_rejected
    entered = Date.new(2018, 6, 15)
    wrong = seeder.fm_date(Date.new(2018, 6, 16))
    mismatch_gets = lambda do |file:, iens:, fields:, flags: "", **|
      return { fields: {}, error: true, malformed: false } unless file.to_s == "9000011" && fields.to_s == ".08"

      { fields: { ".08" => { internal: wrong.to_s, external: "JUN 16, 2018" } }, error: false, malformed: false }
    end
    error = stubbed(gets_entry: mismatch_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
    assert_match(/2018-06-16/, error.message)
  end

  def test_seed_problem_entered_as_string_raises_before_any_rpc
    stubbed do
      assert_raises(ArgumentError) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: "2018-06-15"
        )
      end
    end
    assert_empty twin.calls
  end

  def test_seed_problem_entered_as_datetime_raises_before_any_rpc
    stubbed do
      assert_raises(ArgumentError) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
          entered: DateTime.new(2018, 6, 15, 12, 0, 0)
        )
      end
    end
    assert_empty twin.calls
  end

  def test_seed_problem_onset_not_a_date_raises_before_any_rpc
    stubbed do
      assert_raises(ArgumentError) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
          entered: Date.new(2018, 6, 15), onset: "2018-06-15"
        )
      end
      assert_raises(ArgumentError) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
          entered: Date.new(2018, 6, 15), onset: DateTime.new(2018, 6, 15, 8, 0, 0)
        )
      end
    end
    assert_empty twin.calls
  end

  def test_seed_problem_filer_nil_reply_raises_seed_rejected
    error = stubbed(filer: ->(**) { }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
  end

  def test_seed_problem_filer_reply_without_success_key_raises_seed_rejected
    error = stubbed(filer: ->(**) { { iens: {}, errors: [] } }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
  end

  # Filer reply gates DATE ENTERED even when a stubbed PROBLEM read-back would match.
  def test_seed_problem_date_entered_filer_refusal_cannot_be_saved_by_matching_read_back_stub
    entered = Date.new(2018, 6, 15)
    fm_internal = seeder.fm_date(entered).to_s
    matching_read_back = problem_read_back_gets(fm_internal:, icd_ien: "5001")
    filer_replies = [
      nil,
      { success: false, errors: [ "filer refused DATE ENTERED" ] },
      { iens: {}, errors: [ "no success key" ] }
    ]
    filer_replies.each do |filer_reply|
      read_back_calls = 0
      traced_read_back = lambda do |**kw|
        if kw.fetch(:file).to_s == "9000011" && %w[.08 .01].include?(kw.fetch(:fields).to_s)
          read_back_calls += 1
        end
        matching_read_back.call(**kw)
      end
      local_twin = FakeTwin.new
      local_seeder = SEEDER.new(local_twin)
      error = ParityHarness::RpcDoubles.with_rpc_stubs(
        local_twin, filer: ->(**) { filer_reply }, gets_entry: traced_read_back
      ) do
        assert_raises(REJECTED) do
          local_seeder.seed_problem(
            dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
          )
        end
      end
      assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
      assert_match(/2018-06-15/, error.message)
      assert_equal 0, read_back_calls,
        "filer reply #{filer_reply.inspect} must not be overridden by a matching .08/.01 read-back stub"
      assert_equal 1, local_twin.calls_to(:delete).size, "post-add DATE ENTERED filer failure must roll back"
    end
  end

  def test_seed_problem_date_entered_gets_entry_error_raises_seed_rejected
    broken = lambda do |file:, iens:, fields:, **_|
      return { fields: {}, error: true, malformed: false } if file.to_s == "9000011" && fields.to_s == ".08"

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields)
    end
    error = stubbed(gets_entry: broken) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
    assert_match(/unreadable/i, error.message)
  end

  def test_seed_problem_date_entered_unparseable_internal_names_the_raw_value
    bad_internal = "not-a-fm-date"
    bad_gets = lambda do |file:, iens:, fields:, **_|
      return { fields: {}, error: true, malformed: false } unless file.to_s == "9000011" && fields.to_s == ".08"

      { fields: { ".08" => { internal: bad_internal, external: bad_internal } }, error: false, malformed: false }
    end
    error = stubbed(gets_entry: bad_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
    assert_includes error.message, bad_internal
  end

  def test_seed_problem_date_entered_blank_internal_raises_seed_rejected
    blank_gets = lambda do |file:, iens:, fields:, **_|
      return { fields: { ".08" => { internal: "", external: "" } }, error: false, malformed: false } if
        file.to_s == "9000011" && fields.to_s == ".08"

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields)
    end
    error = stubbed(gets_entry: blank_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/2018-06-15/, error.message)
    assert_match(/unreadable/i, error.message)
  end

  def test_seed_problem_wrong_dot_01_read_back_raises_seed_rejected
    wrong_ien = "4999"
    dot_one_gets = lambda do |file:, iens:, fields:, flags: "", **kw|
      return { fields: { ".01" => { internal: wrong_ien, external: wrong_ien } }, error: false, malformed: false } if
        file.to_s == "9000011" && fields.to_s == ".01" && flags.to_s.include?("I")

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields, flags: flags, **kw)
    end
    error = stubbed(gets_entry: dot_one_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/E11\.9/, error.message)
    assert_match(/4999/, error.message)
  end

  def test_seed_problem_rollback_calls_delete_when_dot_01_read_back_is_wrong
    dot_one_gets = lambda do |file:, iens:, fields:, flags: "", **kw|
      if file.to_s == "9000011" && fields.to_s == ".01" && flags.to_s.include?("I")
        return { fields: { ".01" => { internal: "4999", external: "4999" } }, error: false, malformed: false }
      end

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields, flags: flags, **kw)
    end
    error = stubbed(gets_entry: dot_one_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    deletes = twin.calls.select { |c| c.api == :delete }
    assert_equal 1, deletes.size
    assert_match(/rolled back/i, error.message)
  end

  def test_seed_problem_rollback_calls_delete_when_date_entered_filer_refused
    entered = Date.new(2018, 6, 15)
    error = stubbed(filer: ->(**) { { success: false, iens: {}, errors: [ "no" ] } }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    deletes = twin.calls.select { |c| c.api == :delete }
    assert_equal 1, deletes.size, "expected Problem.delete after a successful add when DATE ENTERED fails"
    assert_equal :provider, deletes.first.persona
    assert_equal 7, deletes.first.args.first.to_i
    assert_equal FIRST_PROBLEM, deletes.first.args[1].to_i
    refute deletes.first.kwargs.fetch(:reason).to_s.empty?
    assert_match(/rolled back/i, error.message)
  end

  def test_seed_problem_rollback_delete_failure_message_names_remaining_problem
    entered = Date.new(2018, 6, 15)
    error = stubbed(
      filer: ->(**) { { success: false, iens: {}, errors: [ "no" ] } },
      delete: ->(_dfn, _ien, **_) { { success: false, ien: FIRST_PROBLEM } }
    ) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b.*remains on the twin/i, error.message)
  end

  def test_seed_problem_rollback_delete_raise_yields_seed_rejected_naming_broker_error
    entered = Date.new(2018, 6, 15)
    broker_closed = IOError.new("broker closed")
    error = stubbed(
      filer: ->(**) { { success: false, iens: {}, errors: [ "filer down" ] } },
      delete: ->(_dfn, _ien, **_) { raise broker_closed }
    ) do
      error = assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    refute_kind_of IOError, error
    assert_match(/2018-06-15|date entered|filer down/i, error.message, "must name the original post-add failure")
    assert_match(/problem #{FIRST_PROBLEM}\b.*remains on the twin/i, error.message)
    assert_match(/broker closed/i, error.message)
  end

  def test_seed_problem_add_success_without_ien_raises_seed_rejected
    error = stubbed(add: ->(_dfn, _problem) { { success: true, raw: "" } }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/no problem IEN/i, error.message)
    assert_match(/rollback/i, error.message)
    refute_match(/KeyError|fetch\(:ien\)/i, error.message)
  end

  def test_seed_problem_add_success_with_non_integer_ien_raises_seed_rejected
    error = stubbed(add: ->(_dfn, _problem) { { success: true, ien: "not-an-ien", raw: "" } }) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2018, 6, 15)
        )
      end
    end
    assert_match(/no problem IEN/i, error.message)
    assert_match(/rollback/i, error.message)
  end

  def test_seed_problem_empty_status_raises_argument_error_before_any_rpc
    stubbed do
      assert_raises(ArgumentError) { seeder.seed_problem(dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "", entered: Date.new(2018, 6, 15)) }
    end
    assert_empty twin.calls
  end

  def test_seed_problem_non_string_status_raises_argument_error_before_any_rpc
    stubbed do
      assert_raises(ArgumentError) do
        seeder.seed_problem(dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: :Chronic, entered: Date.new(2018, 6, 15))
      end
    end
    assert_empty twin.calls
  end

  def test_seed_problem_snomed_ct_must_match_rpms_pattern_before_any_rpc
    bad_codes = [ "04054006", "12345", "44054006X", 4_405_4006 ]
    stubbed do
      bad_codes.each do |code|
        assert_raises(ArgumentError) do
          seeder.seed_problem(dfn: 7, icd_code: "E11.9", snomed_ct: code, status: "Chronic", entered: Date.new(2018, 6, 15))
        end
      end
    end
    assert_empty twin.calls
  end

  def test_seed_pov_extra_additional_diagnoses_raises_seed_rejected_naming_codes
    extra_save = lambda do |dfn, provider_duz:, diagnoses: [], **kw|
      if diagnoses.empty?
        ParityHarness::RpcDoubles.default_save({ visit: FIRST_VISIT, pov: FIRST_POV, problem: FIRST_PROBLEM })
          .call(dfn, provider_duz: provider_duz, diagnoses: [], **kw)
      else
        primary = diagnoses.first
        filed = {
          ien: FIRST_POV, icd: primary[:icd], snomed: primary[:snomed], problem_ien: FIRST_PROBLEM,
          additional: [ { ien: 5099, icd: "E11.65" } ]
        }
        {
          success: true, raw: "0", visit_ien: FIRST_VISIT, diagnoses: [ filed ],
          procedures: [], health_factors: [],
          provider: { duz: provider_duz, primary: true, pre_existing: false }, not_filed: [], unattributed: []
        }
      end
    end
    error = stubbed(save: extra_save) do
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      assert_raises(REJECTED) do
        seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "E11.9", snomed_ct: "44054006")
      end
    end
    assert_match(/E11\.65/, error.message)
    assert_match(/additional|extra/i, error.message)
  end

  def test_seed_problem_date_entered_readback_stray_flag_raises_seed_rejected
    entered = Date.new(2018, 6, 15)
    fm_internal = seeder.fm_date(entered)
    stray_gets = lambda do |file:, iens:, fields:, flags: "", **kw|
      if file.to_s == "9000011" && fields.to_s == ".08" && flags.to_s.include?("I")
        return {
          fields: { ".08" => { internal: fm_internal.to_s, external: "JUN 15, 2018" } },
          error: false, malformed: false, stray: true
        }
      end

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields, flags: flags, **kw)
    end
    error = stubbed(gets_entry: stray_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/stray|trust|verify/i, error.message)
    assert_equal 1, twin.calls_to(:delete).size, "post-add verify failure must roll back through Problem.delete"
  end

  def test_seed_problem_diagnosis_readback_altered_flag_raises_seed_rejected
    entered = Date.new(2018, 6, 15)
    icd_ien = "5001"
    altered_gets = lambda do |file:, iens:, fields:, flags: "", **kw|
      if file.to_s == "9000011" && fields.to_s == ".01" && flags.to_s.include?("I")
        return {
          fields: { ".01" => { internal: icd_ien, external: "E11.9" } },
          error: false, malformed: false, altered: true
        }
      end

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields, flags: flags, **kw)
    end
    error = stubbed(gets_entry: altered_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/altered|trust|verify/i, error.message)
    assert_equal 1, twin.calls_to(:delete).size
  end

  def test_seed_problem_date_entered_readback_malformed_flag_raises_seed_rejected
    entered = Date.new(2018, 6, 15)
    fm_internal = seeder.fm_date(entered)
    malformed_gets = lambda do |file:, iens:, fields:, flags: "", **kw|
      if file.to_s == "9000011" && fields.to_s == ".08" && flags.to_s.include?("I")
        return {
          fields: { ".08" => { internal: fm_internal.to_s, external: "JUN 15, 2018" } },
          error: false, malformed: true
        }
      end

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields, flags: flags, **kw)
    end
    error = stubbed(gets_entry: malformed_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    assert_match(/problem #{FIRST_PROBLEM}\b/, error.message)
    assert_match(/malformed|trust|verify/i, error.message)
    assert_equal 1, twin.calls_to(:delete).size
  end

  def test_seed_problem_rollback_calls_delete_when_dot_08_readback_mismatch
    entered = Date.new(2018, 6, 15)
    wrong = seeder.fm_date(Date.new(2018, 6, 16))
    mismatch_gets = lambda do |file:, iens:, fields:, flags: "", **|
      return { fields: { ".08" => { internal: wrong.to_s, external: "JUN 16, 2018" } }, error: false, malformed: false } if
        file.to_s == "9000011" && fields.to_s == ".08" && flags.to_s.include?("I")

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(file: file, iens: iens, fields: fields, flags: flags)
    end
    stubbed(gets_entry: mismatch_gets) do
      assert_raises(REJECTED) do
        seeder.seed_problem(
          dfn: 7, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic", entered: entered
        )
      end
    end
    deletes = twin.calls_to(:delete)
    assert_equal 1, deletes.size, "expected Problem.delete after a .08 read-back mismatch"
    assert_equal :provider, deletes.first.persona
    assert_equal FIRST_PROBLEM, deletes.first.args[1].to_i
  end

  def test_seed_pov_resolves_i10_to_rpms_spelling_when_only_i10_dot_is_on_file
    stubbed do |state|
      state[:fileman]["80"] = { "5002" => { ".01" => "I10." } }
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "I10", snomed_ct: "38341003")
      pov_save = twin.calls_to(:save).find { |c| Array(c.kwargs[:diagnoses]).any? }
      assert_equal "I10.", pov_save.kwargs[:diagnoses].first[:icd]
    end
  end

  def test_seed_problem_resolves_i10_and_sends_rpms_spelling_to_bgoprob_set
    stubbed do |state|
      state[:fileman]["80"] = { "5002" => { ".01" => "I10." } }
      seeder.seed_problem(dfn: 7, icd_code: "I10", snomed_ct: "38341003", status: "Chronic", entered: Date.new(2019, 1, 1))
      icd_sent = twin.calls_to(:add).first.args[1][:icd_code]
      assert_equal "I10.", icd_sent
    end
  end

  def test_e11_without_dot_does_not_match_e11_dot_nine_on_file
    stubbed do |state|
      state[:fileman]["80"] = { "5001" => { ".01" => "E11.9" } }
      assert_raises(REJECTED) do
        seeder.seed_problem(dfn: 7, icd_code: "E11", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2019, 1, 1))
      end
      assert_empty twin.calls_to(:add)
    end
  end

  def test_absent_icd_still_refused_before_problem_add
    stubbed do
      assert_raises(REJECTED) do
        seeder.seed_problem(dfn: 7, icd_code: "ZZZ.99", snomed_ct: "44054006", status: "Chronic", entered: Date.new(2019, 1, 1))
      end
      assert_empty twin.calls_to(:add)
    end
  end

  def test_seed_pov_read_back_compares_filed_icd_with_resolved_rpms_spelling
    other_code = lambda do |_dfn, diagnoses: [], **_|
      { success: true, raw: "0", visit_ien: FIRST_VISIT,
        diagnoses: diagnoses.map { |d| { ien: FIRST_POV, icd: "I10", snomed: d[:snomed], problem_ien: FIRST_PROBLEM } } }
    end
    error = nil
    stubbed(save: other_code) do |state|
      state[:fileman]["80"] = { "5002" => { ".01" => "I10." } }
      visit = seeder.seed_visit(dfn: 5, date: Date.new(2025, 6, 10), clinic: "01")
      error = assert_raises(REJECTED) do
        seeder.seed_pov(visit_ien: visit, dfn: 5, icd_code: "I10", snomed_ct: "38341003")
      end
    end
    assert_match(/I10\./, error.message)
  end

  # Without a leading "@" in FIELDS, LIST^DIC packs its default columns (the
  # indexed value and the .01) before the requested fields, so piece 1 is not
  # the first field asked for. Every list read the seeder sends names "@;…",
  # as rpms-rpc's own readers do ("@;.01;1;2I").
  def test_every_list_read_asks_for_the_packed_fields_only
    stubbed do
      dfn = seeder.seed_patient(id: "L1", sex: "F", dob: Date.new(1975, 7, 1), community: "EXAMPLE TOWN")
      visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "01")
      seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "E11.9", snomed_ct: "44054006")
      seeder.seed_problem(dfn: dfn, icd_code: "I10", snomed_ct: "38341003", status: "Chronic", entered: Date.new(2019, 6, 1))
    end

    reads = twin.calls.select { |c| %i[list_all lister].include?(c.api) }
    refute_empty reads
    reads.each do |read|
      fields = read.kwargs[:fields].to_s
      assert_equal "@", fields.split(";").first,
        "#{read.api}(file: #{read.kwargs[:file]}) must ask for FIELDS \"@;…\", got #{fields.inspect}"
    end
  end

  # -- show: read-back through DDR GETS ENTRY DATA ----------------------------

  def test_show_reads_the_patient_back_through_ddr_gets
    record = stubbed do
      dfn = seeder.seed_patient(id: "R1", sex: "F", dob: Date.new(1975, 7, 1))
      seeder.show(dfn)
    end

    gets = twin.calls_to(:gets_entry)
    refute_empty gets, "read-back goes through RpmsRpc::DdrFileman.gets_entry (DDR GETS ENTRY DATA)"
    assert gets.any? { |c| c.kwargs[:file].to_s == "2" && c.kwargs[:iens].to_s == "#{FIRST_DFN}," }, "PATIENT (#2) entry #{FIRST_DFN}"

    assert_kind_of Hash, record
    assert_equal "ZZROOKPARITY,R1", record[:name]
    assert_equal "F", record[:sex]
    assert_equal Date.new(1975, 7, 1), record[:dob]
    assert_equal 1, record[:beneficiary_ien].to_i, "classification (#9000001 1111) reads back as the BENEFICIARY IEN"
  end

  private

  def date_entered_internal_gets(internal)
    e11_icd_ien = ParityHarness::RpcDoubles.icd_diagnosis_ien(ParityHarness::RpcDoubles.fileman, "E11.9")
    lambda do |file:, iens:, fields:, flags: "", **kw|
      if file.to_s == "9000011" && flags.to_s.include?("I")
        case fields.to_s
        when ".08"
          return {
            fields: { ".08" => { internal: internal.to_s, external: "JUN 15, 2018" } },
            error: false, malformed: false
          }
        when ".01"
          return {
            fields: { ".01" => { internal: e11_icd_ien.to_s, external: "E11.9" } },
            error: false, malformed: false
          }
        end
      end

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(
        file: file, iens: iens, fields: fields, flags: flags, **kw
      )
    end
  end

  def problem_read_back_gets(fm_internal:, icd_ien:)
    lambda do |file:, iens:, fields:, flags: "", **kw|
      if file.to_s == "9000011" && flags.to_s.include?("I")
        case fields.to_s
        when ".08"
          return {
            fields: { ".08" => { internal: fm_internal.to_s, external: "JUN 15, 2018" } },
            error: false, malformed: false
          }
        when ".01"
          return {
            fields: { ".01" => { internal: icd_ien.to_s, external: "E11.9" } },
            error: false, malformed: false
          }
        end
      end

      ParityHarness::RpcDoubles.default_gets_entry(ParityHarness::RpcDoubles.fileman).call(
        file: file, iens: iens, fields: fields, flags: flags, **kw
      )
    end
  end

  # Encounter.save takes a Time/DateTime or a FileMan date-time string.
  def seed_date(datetime)
    case datetime
    when Date, Time then datetime.to_date
    when String
      m = datetime.match(/\A(\d{3})(\d{2})(\d{2})/) or flunk "not a FileMan date-time: #{datetime.inspect}"
      Date.new(m[1].to_i + 1700, m[2].to_i, m[3].to_i)
    else flunk "datetime must be a Time, a Date or a FileMan string, got #{datetime.inspect}"
    end
  end
end
