# frozen_string_literal: true

require "test_helper"
require "date"
require_relative "support/rpc_fake_twin"
require_relative "../../features/parity/support/crs_twin"
require_relative "../../features/parity/support/fileman_seeder"
require_relative "support/live_gate"

# Environment gate for the #99 CRS driver, as RPC checks (rook#142): the
# parity oracle — an openrpms twin with the pinned BGP build — is reached
# through rpms-rpc's brokers, all three personas sign on, the server's clock
# answers, CRS answers through RpmsRpc::Crs, and a seed round-trips. With no
# twin variables set the suite skips, and a skip is not a pass. A partial
# configuration fails, naming each missing variable. Nothing here runs
# direct-mode M.
#
# Seeding runs as the registration and provider personas. The CRS checks run
# as the OPERATOR over CIA: on these images BGPGRPC is held by the operator
# alone (openrpms#1306 asks which persona should hold it), and the BGPG
# report output is readable over CIA only (RpmsRpc::Crs).
class CrsTwinSmokeTest < Minitest::Test
  include ParityHarness::LiveGate

  def setup
    require_live_twin!
    ParityHarness::RpcDoubles.rpms_rpc!
  end

  def twin = (@twin ||= ParityHarness::CrsTwin.from_env)
  def seeder = (@seeder ||= ParityHarness::FilemanSeeder.new(twin))
  def unique_id = "SMK#{Time.now.strftime('%H%M%S')}#{rand(100)}"

  # -- sign-on ------------------------------------------------------------------

  def test_both_personas_sign_on_through_rpms_rpc
    twin.as_registration do |cia, bmx|
      assert_kind_of RpmsRpc::CiaClient, cia
      assert_kind_of RpmsRpc::BmxClient, bmx
      assert cia.authenticated?, "registration persona must be signed on over CIA"
      assert bmx.authenticated?, "the duplicate lookup needs a signed-on BMX session (rpms-rpc docs/REGISTRATION_SAFETY.md)"
      assert_equal cia.duz, bmx.duz, "both sessions must be the same user, or Registration answers :identity_unverifiable"
      assert_same cia, RpmsRpc.client
    end

    twin.as_provider do |cia|
      assert_kind_of RpmsRpc::CiaClient, cia
      assert cia.authenticated?, "provider persona must be signed on over CIA"
      assert_operator cia.duz.to_i, :>, 0
      assert_same cia, RpmsRpc.client
    end

    provider_duz = twin.as_provider { |cia| cia.duz }
    twin.as_operator do |cia|
      assert_kind_of RpmsRpc::CiaClient, cia, "the BGPG RPCs go over CIA"
      assert cia.authenticated?, "operator persona must be signed on over CIA"
      assert_operator cia.duz.to_i, :>, 0
      refute_equal provider_duz, cia.duz, "the operator is a different user from the provider"
      assert_same cia, RpmsRpc.client
    end
  end

  # -- server clock -------------------------------------------------------------

  def test_the_server_clock_answers_through_orwu_dt
    now = twin.as_provider { RpmsRpc::ServerClock.now }

    assert_kind_of Time, now
    assert_in_delta Time.now.to_f, now.to_f, 24 * 3600, "the twin's clock should be within a day of ours"
  end

  # -- CRS through its own RPCs, as the operator (the BGPGRPC holder) ---------

  def test_crs_taxonomies_are_loaded_through_the_bgpg_rpcs
    taxonomies = twin.as_operator { RpmsRpc::Crs.taxonomies }

    names = taxonomies.map { |t| t[:name] }
    refute_empty names, "BGPG 25 GET TAXONOMY must list the CRS package taxonomies"
    assert_includes names, "SURVEILLANCE DIABETES"
    assert_includes names, "BGP HGBA1C LOINC CODES"
    assert taxonomies.any? { |t| t[:kind] == "Lab" }, "the site lab taxonomies must be populated"
  end

  def test_crs_lists_the_national_gpra_indicators
    indicators = twin.as_operator { RpmsRpc::Crs.indicators }

    refute_empty indicators
    assert indicators.all? { |i| i[:ien].to_i.positive? && !i[:name].to_s.empty? }
  end

  # -- the seeding round trip ---------------------------------------------------

  def test_rpc_seeding_round_trip
    dfn = seeder.seed_patient(id: unique_id, sex: "F", dob: Date.new(1975, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "28")
    pov = seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "E11.9", snomed_ct: "44054006")

    assert_operator dfn, :>, 0
    assert_operator visit, :>, 0
    assert_operator pov[:ien].to_i, :>, 0, "the V POV must be read back"
    assert_operator pov[:problem_ien].to_i, :>, 0, "BEHOENPC links every POV to a problem; the link must be reported"

    record = seeder.show(dfn)
    assert_match(/\AZZROOKPARITY,SMK/, record[:name])
    assert_equal "F", record[:sex]
    assert_equal Date.new(1975, 7, 1), record[:dob]
    assert_operator record[:beneficiary_ien].to_i, :>, 0, "beneficiary 01 must read back as a BENEFICIARY pointer"

    povs, problems = twin.as_provider { [ RpmsRpc::Pov.for_visit(visit), RpmsRpc::Problem.for_patient(dfn) ] }
    assert_equal [ pov[:ien] ], povs.map { |p| p[:ien].to_i }, "the visit carries exactly the POV seeded"
    assert_includes problems.map { |p| p[:ien].to_i }, pov[:problem_ien].to_i,
      "the diabetic POV also put diabetes on the problem list — what the parity population must account for"
  end

  # PROBLEM (#9000011) .12 STATUS is the set
  #   A:CHRONIC; I:INACTIVE; D:DELETED; S:SUB-ACUTE; E:EPISODIC; O:SOCIAL; R:ROUTINE/ADMIN
  # (^DD(9000011,.12,0) read on bcer-9.0-20261119-f67498c-ydb), so the code
  # for Chronic is A. rpms-rpc#923's warning is about the VALUE SENT: BGOPROB
  # SET takes the status by name, and a letter sent in its place is filed as
  # EPISODIC. Sending "Chronic" must therefore read back as .12 = A, external
  # CHRONIC — pinned independently through DDR GETS, not through the list
  # RPC's own rendering of the same code.
  def test_a_problem_seeded_by_name_reads_back_as_chronic
    dfn = seeder.seed_patient(id: unique_id, sex: "M", dob: Date.new(1970, 7, 1))
    ien = seeder.seed_problem(
      dfn: dfn, icd_code: "E11.9", snomed_ct: "44054006", status: "Chronic",
      entered: Date.new(2018, 6, 15), onset: Date.new(2018, 6, 15)
    )

    status = twin.as_provider do
      RpmsRpc::DdrFileman.gets_entry(file: "9000011", iens: "#{ien},", fields: ".12", flags: "IE")
    end
    refute status[:error], "PROBLEM #{ien} .12 must be readable: #{status.inspect}"
    assert_equal "A", status[:fields].dig(".12", :internal), "Chronic files as .12 = A (the DD's code for CHRONIC)"
    assert_equal "CHRONIC", status[:fields].dig(".12", :external).to_s.upcase, "not EPISODIC: the name was sent, not a letter"

    listed = twin.as_provider { RpmsRpc::Problem.for_patient(dfn) }.find { |p| p[:ien].to_i == ien }
    refute_nil listed, "the problem must be on the patient's list (ORQQPL LIST)"
    assert_equal "A", listed[:status].to_s, "ORQQPL LIST shows the same code DDR read"
  end

  def test_measurement_seeding_round_trip
    dfn = seeder.seed_patient(id: unique_id, sex: "F", dob: Date.new(1975, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 1), clinic: "28")
    bp_ien = seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "BP", value: "128/78")
    phq_ien = seeder.seed_measurement(visit_ien: visit, dfn: dfn, type: "PHQ9", value: 4)

    assert_operator bp_ien, :>, 0
    assert_operator phq_ien, :>, 0

    rows = twin.as_provider { RpmsRpc::Measurement.for_visit(visit) }
    refute_nil rows, "visit measurements must be readable through BGOVMSR GET"
    bp_row = rows.find { |r| r[:type].to_s == "BP" }
    phq_row = rows.find { |r| r[:type].to_s == "PHQ9" }
    refute_nil bp_row, "expected a BP row on the visit: #{rows.inspect}"
    refute_nil phq_row, "expected a PHQ9 row on the visit: #{rows.inspect}"
    assert_equal "128/78", bp_row[:value].to_s
    assert_equal "4", phq_row[:value].to_s
    assert_equal bp_ien, bp_row[:measurement_ien].to_i
    assert_equal phq_ien, phq_row[:measurement_ien].to_i
    assert_equal visit, bp_row[:visit_ien].to_i
    assert_equal visit, phq_row[:visit_ien].to_i
  end

  # -- a failed lookup writes nothing ------------------------------------------

  def test_an_unknown_community_files_no_patient
    id = unique_id
    assert_raises(ParityHarness::FilemanSeeder::SeedRejected) do
      seeder.seed_patient(id: id, sex: "F", dob: Date.new(1975, 7, 1), community: "ZZ NO SUCH COMMUNITY")
    end

    found = twin.as_registration { RpmsRpc::DdrFileman.list_all(file: "2", fields: ".01", part: "ZZROOKPARITY,#{id}", xref: "B") }
    assert_empty found, "a rejected seed must not have registered a patient"
  end

  # BEHOENPC SAVE files the SNOMED concept's own ICD and ignores the code sent,
  # and would also put the concept on the problem list. So the unknown code
  # must be refused by the seeder's exact-match lookup in ICD DIAGNOSIS (#80)
  # before the save — the twin has ZZZ.999, which a prefix match would find.
  def test_seed_pov_with_i10_succeeds_on_the_twin
    dfn = seeder.seed_patient(id: unique_id, sex: "F", dob: Date.new(1975, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "28")

    pov = seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "I10", snomed_ct: "38341003")

    assert_operator pov[:ien].to_i, :>, 0
    assert_operator pov[:problem_ien].to_i, :>, 0
  end

  def test_problem_then_pov_same_concept_leaves_one_undeleted_problem_with_matching_dot_01
    dfn = seeder.seed_patient(id: unique_id, sex: "M", dob: Date.new(1970, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "28")
    icd80_ien = twin.as_provider do
      rows = RpmsRpc::DdrFileman.list_all(file: "80", fields: "@;.01", part: "I10", xref: "B")
      row = rows.find { |e| e[:pieces].first == "I10." } || rows.find { |e| e[:pieces].first == "I10" }
      refute_nil row, "twin must hold I10 or I10. in ICD DIAGNOSIS (#80)"
      row[:ien].to_i
    end
    problem_ien = seeder.seed_problem(
      dfn: dfn, icd_code: "I10", snomed_ct: "38341003", status: "Chronic",
      entered: Date.new(2018, 6, 15)
    )
    pov = seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "I10", snomed_ct: "38341003")

    assert_equal problem_ien, pov[:problem_ien]

    listed = twin.as_provider { RpmsRpc::Problem.for_patient(dfn) }
    active = listed.reject { |p| p[:status].to_s == "D" }
    matching = active.select do |p|
      dot01 = twin.as_provider do
        RpmsRpc::DdrFileman.gets_entry(file: "9000011", iens: "#{p[:ien].to_i},", fields: ".01", flags: "I")
          .dig(:fields, ".01", :internal).to_s.to_i
      end
      dot01 == icd80_ien
    end
    assert_equal 1, matching.size,
      "expected exactly one undeleted problem with .01 = #{icd80_ien}, got #{matching.map { |p| p[:ien] }.inspect}"
  end

  def test_an_unknown_icd_code_files_no_pov_and_no_problem
    dfn = seeder.seed_patient(id: unique_id, sex: "F", dob: Date.new(1975, 7, 1))
    visit = seeder.seed_visit(dfn: dfn, date: Date.new(2025, 6, 10), clinic: "28")

    error = assert_raises(ParityHarness::FilemanSeeder::SeedRejected) do
      seeder.seed_pov(visit_ien: visit, dfn: dfn, icd_code: "ZZZ.99", snomed_ct: "44054006")
    end
    assert_match(/ZZZ\.99/, error.message)

    povs, problems = twin.as_provider { [ RpmsRpc::Pov.for_visit(visit), RpmsRpc::Problem.for_patient(dfn) ] }
    assert_empty povs, "a rejected POV must leave the visit without one"
    assert_empty problems, "nothing was sent, so BEHOENPC filed no problem for the concept either"
  end
end
