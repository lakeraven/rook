# frozen_string_literal: true

require "date"
require "minitest/mock"

# Test double for the parity harness's RPMS twin at the rpms-rpc MODULE
# boundary (rook#142). Nothing here touches a wire: the twin double records
# which persona each rpms-rpc call ran under, and the rpms-rpc API modules
# the seeder drives (Registration, Encounter, Problem, Measurement,
# DdrFileman, SchedulingSetup) are stubbed with Minitest's stub to answer from a small
# in-memory FileMan. Shared by test/parity/*_test.rb and
# features/harness/step_definitions.
#
# The twin interface the seeder is written against:
#
#   twin.as_registration { |cia, bmx| ... }  RpmsRpc.client is the CIA session
#                                            signed on as the REGISTRATION
#                                            persona; Registration's duplicate
#                                            lookup client is the BMX session
#                                            signed on as the same user.
#   twin.as_provider { |cia| ... }           RpmsRpc.client is the CIA session
#                                            signed on as the PROVIDER persona.
#   twin.as_operator { |cia| ... }           RpmsRpc.client is the CIA session
#                                            signed on as the OPERATOR persona —
#                                            the only holder of BGPGRPC on these
#                                            images (openrpms#1306), so the CRS
#                                            RPCs run here, over CIA.
#
# Each yielded client answers #duz and #division ({ ien:, name:, ... }) the way
# RpmsRpc::Client does after sign-on.
module ParityHarness
  module RpcDoubles
    # A signed-on broker client as the seeder sees it: identity only.
    FakeClient = Struct.new(:duz, :division, :label, keyword_init: true) do
      def authenticated? = true
      def to_s = label
    end

    REGISTRATION_DUZ = 61
    PROVIDER_DUZ = 77
    OPERATOR_DUZ = 1
    DIVISION = { ien: 2, name: "EXAMPLE HEALTH CENTER", station: "999901", default: true }.freeze

    # The twin double: personas and a call log.
    class FakeTwin
      Call = Struct.new(:api, :args, :kwargs, :persona, keyword_init: true)

      attr_reader :calls, :persona, :registration_cia, :registration_bmx, :provider_cia, :operator_cia

      def initialize
        @calls = []
        @persona = nil
        @registration_cia = FakeClient.new(duz: REGISTRATION_DUZ, division: DIVISION, label: "cia:registration")
        @registration_bmx = FakeClient.new(duz: REGISTRATION_DUZ, division: DIVISION, label: "bmx:registration")
        @provider_cia = FakeClient.new(duz: PROVIDER_DUZ, division: DIVISION, label: "cia:provider")
        @operator_cia = FakeClient.new(duz: OPERATOR_DUZ, division: DIVISION, label: "cia:operator")
      end

      def as_registration
        scoped(:registration) { yield @registration_cia, @registration_bmx }
      end

      def as_provider
        scoped(:provider) { yield @provider_cia }
      end

      def as_operator
        scoped(:operator) { yield @operator_cia }
      end

      def record(api, args, kwargs)
        @calls << Call.new(api: api, args: args, kwargs: kwargs, persona: @persona)
      end

      def calls_to(api) = @calls.select { |c| c.api == api }

      private

      def scoped(persona)
        previous = @persona
        @persona = persona
        yield
      ensure
        @persona = previous
      end
    end

    # The twin's FileMan, as the seeder may read it through rpms-rpc: file =>
    # ien => field => internal value. Synthetic throughout.
    #
    #   9999999.25 BENEFICIARY        .01 NAME, .02 CODE
    #   9999999.05 COMMUNITY          .01 NAME, .02 COUNTY, .03 STATE, .07 CODE,
    #                                 .08 STCTYCOM INDEX ("C" xref)
    #   9002226    TAXONOMY            .01 NAME, .02 BRIEF DESCRIPTION, .05 CREATOR,
    #                                 .09 DATE CREATED, .15 FILE
    #   9002226.02101 taxonomy members .01 LOW VALUE, .02 HIGH VALUE
    #   90241.02   BGP SITE PARAMETERS .01 LOCATION, .04 INCLUDE DATA IN WEB EISS?,
    #                                 .05 DEFAULT COMMUNITY TAXONOMY
    #   40.7       CLINIC STOP        .01 NAME, 1 CODE
    #   44         HOSPITAL LOCATION  .01 NAME, 2 TYPE (C clinic, W ward, M
    #                                 module), 8 STOP CODE NUMBER (ptr 40.7),
    #                                 2505 INACTIVATE DATE, 2506 REACTIVATE DATE.
    #                                 Stop 01 is carried by a ward (2) ahead of
    #                                 the clinic (3) in IEN order; stop 77 has an
    #                                 inactivated location (6) and an active one
    #                                 (7); stop 88's location was inactivated
    #                                 then reactivated; stop 66's has a future
    #                                 inactivation; stop 55 has only an
    #                                 inactivated location; stop 44 only a ward
    #                                 and a module
    #   80         ICD DIAGNOSIS      .01 CODE NUMBER — ZZZ.999 is a trap: a
    #                                 prefix match on "ZZZ.99" finds it, an
    #                                 exact match does not
    #   2          PATIENT            .01 NAME, .02 SEX, .03 DOB, .351 DATE OF DEATH
    #                                 (filled by register; ZZROOKPARITY,T10 is already
    #                                 there, a trap for a prefix match on T1)
    #   9000001    IHS PATIENT        1111 CLASSIFICATION/BENEFICIARY (ptr 9999999.25)
    #   60         LABORATORY TEST     .01 NAME, 3 TYPE, 17 HIGHEST URGENCY, 4
    #                                 SUBSCRIPT, 51 PRINT NAME, 999999902 IHS LOINC
    #   95.3       LAB LOINC          .01 LOINC code prefix
    #   9002228    LAB TAXONOMY       .01 NAME
    #   9002228.02101 members         .01 LAB TEST (ptr 60)
    #   9000010.09 V LAB              .01 LAB TEST, .02 PATIENT, .03 VISIT, .04
    #                                 RESULTS, 1201 COLLECTION DATE/TIME,
    #                                 1113 LOINC CODE (ptr 95.3)
    #   9999999.07 MEASUREMENT TYPE   .01 TYPE abbreviation (BP, PHQ2, PHQ9, …)
    #   9000010.01 V MEASUREMENT      .01 ptr 9999999.07, .02 PATIENT, .03 VISIT, .04 VALUE
    def self.fileman
      {
        "9999999.25" => { "1" => { ".01" => "INDIAN/ALASKA NATIVE", ".02" => "01" },
                          "2" => { ".01" => "NON-INDIAN", ".02" => "99" } },
        "9999999.05" => { "1" => { ".01" => "UNKNOWN", ".02" => "9001", ".03" => "52", ".07" => "999",
                                    ".08" => "9999999" },
                          "12" => { ".01" => "EXAMPLE TOWN" }, "13" => { ".01" => "OTHER TOWN" } },
        "9002226" => {},
        "9002226.02101" => {},
        "90241.02" => {},
        "40.7" => { "5" => { ".01" => "GENERAL", "1" => "01" }, "7" => { ".01" => "DENTAL", "1" => "56" },
                    "9" => { ".01" => "PODIATRY", "1" => "77" }, "10" => { ".01" => "OPTOMETRY", "1" => "88" },
                    "11" => { ".01" => "AUDIOLOGY", "1" => "66" }, "12" => { ".01" => "NUTRITION", "1" => "55" },
                    "13" => { ".01" => "INPATIENT", "1" => "44" } },
        "44" => { "2" => { ".01" => "EXAMPLE MEDICAL WARD", "2" => "W", "8" => "5" },
                  "3" => { ".01" => "EXAMPLE GENERAL CLINIC", "2" => "C", "8" => "5" },
                  "4" => { ".01" => "EXAMPLE DENTAL CLINIC", "2" => "C", "8" => "7" },
                  "6" => { ".01" => "EXAMPLE OLD PODIATRY", "2" => "C", "8" => "9", "2505" => "3240101" },
                  "7" => { ".01" => "EXAMPLE PODIATRY", "2" => "C", "8" => "9" },
                  "8" => { ".01" => "EXAMPLE OPTOMETRY", "2" => "C", "8" => "10", "2505" => "3230101", "2506" => "3240601" },
                  "9" => { ".01" => "EXAMPLE AUDIOLOGY", "2" => "C", "8" => "11", "2505" => "3261231" },
                  "10" => { ".01" => "EXAMPLE OLD NUTRITION", "2" => "C", "8" => "12", "2505" => "3240101", "2506" => "" },
                  "11" => { ".01" => "EXAMPLE SURGICAL WARD", "2" => "W", "8" => "13" },
                  "12" => { ".01" => "EXAMPLE LAB MODULE", "2" => "M", "8" => "13" } },
        "80" => { "5001" => { ".01" => "E11.9" }, "5002" => { ".01" => "I10." }, "5003" => { ".01" => "ZZZ.999" } },
        "2" => { "99" => { ".01" => "ZZROOKPARITY,T10", ".02" => "F", ".03" => "2750701" } },
        "9000001" => { "99" => { "1111" => "1" } },
        "60" => { "10" => { ".01" => "SYNTHETIC GLUCOSE", "3" => "I", "17" => "9", "4" => "CH",
                             "51" => "SYNTHETIC GLUCOSE", "999999902" => "8001" },
                  "11" => { ".01" => "SYNTHETIC CBC", "3" => "I", "17" => "9", "4" => "CH",
                            "51" => "SYNTHETIC CBC", "999999902" => "8002" },
                  "12" => { ".01" => "ZZROOKPARITY HGB A1C EXTRA", "3" => "I", "17" => "9", "4" => "CH",
                            "51" => "SYNTHETIC EXTRA A1C", "999999902" => "8001" } },
        "95.3" => { "4548" => { ".01" => "4548" }, "45481" => { ".01" => "45481" },
                    "17856" => { ".01" => "17856" }, "59261" => { ".01" => "59261" },
                    "8001" => { ".01" => "2345" }, "8002" => { ".01" => "5702" } },
        "9002228" => { "5" => { ".01" => "DM AUDIT HGB A1C TAX" },
                       "6" => { ".01" => "OTHER LAB TAXONOMY" },
                       "7" => { ".01" => "DM AUDIT HGB A1C TAX OLD" } },
        # Stock member of DM AUDIT HGB A1C TAX (IEN 5): synthetic glucose, not the harness test.
        "9002228.02101" => { "1,5," => { ".01" => "10" } },
        "9000010.09" => {},
        "9999999.07" => { "4" => { ".01" => "BP" }, "41" => { ".01" => "PHQ2" }, "42" => { ".01" => "PHQ9" } },
        "9000010.01" => {}
      }
    end

    LAB_TAXONOMY_IEN = "5"
    STOCK_TAXONOMY_MEMBER_TEST_IEN = "10"
    LOINC_4548_IEN = "4548"
    LOINC_17856_IEN = "17856"
    LOINC_59261_IEN = "59261"
    ROUTINE_URGENCY_IEN = "9"

    # When set on the +state+ passed to +with_rpc_stubs+, V LAB filer rows for
    # +field+ store +stored_value+ instead of the one sent, and a later GETS
    # ENTRY of that field answers +stored_value+ even when the filer row
    # omitted the field (a blank result's read-back).
    def self.spoof_vlab_field!(state, field, stored_value)
      state[:vlab_spoofs] ||= {}
      state[:vlab_spoofs][field.to_s] = stored_value.to_s
    end

    def self.spoof_vlab_results!(state, stored_value)
      spoof_vlab_field!(state, ".04", stored_value)
    end

    def self.spoof_vlab_collected!(state, stored_value)
      spoof_vlab_field!(state, "1201", stored_value)
    end

    # On DDR GETS ENTRY for V LAB (#9000010.09), force +field+ to answer as
    # +internal+ (e.g. "" for an unfiled .04 on the wire) while other fields
    # still read from FileMan.
    def self.spoof_vlab_gets!(state, field, internal)
      state[:vlab_gets_spoofs] ||= {}
      state[:vlab_gets_spoofs][field.to_s] = internal
    end

    # On DDR GETS ENTRY for V LAB (#9000010.09), drop +field+ from the reply
    # even when it was requested (malformed twin: missing key, not empty value).
    def self.spoof_vlab_missing_gets_field!(state, field)
      state[:vlab_missing_gets_fields] ||= []
      state[:vlab_missing_gets_fields] << field.to_s
    end

    # When set on +state+ passed to +with_rpc_stubs+, the next POV-bearing
    # Encounter.save answers this problem-list IEN on the filed diagnosis
    # instead of allocating the next counter.
    def self.pov_problem_link!(state, ien)
      state[:pov_problem_link] = Integer(ien)
    end

    UNKNOWN_COMMUNITY_IEN = "1"
    FIRST_TAXONOMY_IEN = 1
    FIRST_DFN = 101
    FIRST_VISIT = 301
    FIRST_POV = 501
    FIRST_PROBLEM = 9001
    FIRST_VLAB = 601
    FIRST_MEASUREMENT = 427

    # Runs the block with the rpms-rpc modules stubbed to answer from +twin+'s
    # FileMan. Each stub records its call on the twin with the persona in
    # force. +answers+ overrides a stubbed API with a callable (or a value).
    #
    # Default answers: register files the patient and answers a new DFN;
    # Encounter.save answers success with a visit ien and, per diagnosis, a V
    # POV ien linked to a problem ien; Problem.add answers success with a new
    # ien; DDR reads answer from the FileMan table.
    def self.with_rpc_stubs(twin, answers = {}, &block)
      rpms_rpc!
      fm = fileman
      state = { dfn: FIRST_DFN, visit: FIRST_VISIT, pov: FIRST_POV, problem: FIRST_PROBLEM,
                measurement: FIRST_MEASUREMENT, fileman: fm,
                vlab: FIRST_VLAB, vlab_spoofs: {}, vlab_gets_spoofs: {}, vlab_missing_gets_fields: [] }

      stubs = {
        [ RpmsRpc::Registration, :register ] => answers.fetch(:register) { default_register(state) },
        [ RpmsRpc::Encounter, :save ] => answers.fetch(:save) { default_save(state) },
        [ RpmsRpc::Problem, :add ] => answers.fetch(:add) { default_add(state) },
        [ RpmsRpc::Problem, :delete ] => answers.fetch(:delete) { default_delete(state) },
        [ RpmsRpc::Measurement, :add ] => answers.fetch(:measurement_add) { default_measurement_add(state) },
        [ RpmsRpc::DdrFileman, :list_all ] => answers.fetch(:list_all) { default_list_all(fm) },
        [ RpmsRpc::DdrFileman, :lister ] => answers.fetch(:lister) { default_lister(fm) },
        [ RpmsRpc::DdrFileman, :gets_entry ] => answers.fetch(:gets_entry) { default_gets_entry(fm, state) },
        [ RpmsRpc::DdrFileman, :filer ] => answers.fetch(:filer) { default_filer(state) },
        [ RpmsRpc::SchedulingSetup, :clinic_stops ] => answers.fetch(:clinic_stops) { default_clinic_stops(fm) },
        [ RpmsRpc::Crs, :site_parameters ] => answers.fetch(:site_parameters) { default_site_parameters(fm) },
        [ RpmsRpc::DgPatientSelect, :date_of_death ] => answers.fetch(:date_of_death) { default_date_of_death(fm) }
      }

      apply = lambda do |remaining|
        return block.call(state) if remaining.empty?

        (mod, name), answer = remaining.first
        recorder = lambda do |*args, **kwargs|
          twin.record(name, args, kwargs)
          answer.respond_to?(:call) ? answer.call(*args, **kwargs) : answer
        end
        mod.stub(name, recorder) { apply.call(remaining.drop(1)) }
      end
      apply.call(stubs.to_a)
    end

    # rpms-rpc is a parity-only dependency (Gemfile group :parity). Missing
    # from the bundle it is the first thing this spec fails on, by name.
    def self.rpms_rpc!
      require "rpms_rpc"
    rescue LoadError => e
      raise LoadError, "rpms-rpc is not in the bundle: add it to the Gemfile's :parity group (rook#142) — #{e.message}"
    end

    def self.default_register(state)
      lambda do |attrs|
        dfn = (state[:dfn] += 1) - 1
        fm = state[:fileman]
        # AG files PATIENT .01 stripped and upper-cased, as rpms-rpc sends it.
        fm["2"][dfn.to_s] = { ".01" => attrs[:name].to_s.strip.upcase, ".02" => attrs[:sex].to_s,
                              ".03" => fm_date(attrs[:dob]).to_s }
        fm["9000001"][dfn.to_s] = { "1111" => attrs[:classification].to_s }
        { success: true, dfn: dfn, created: true, hrn: dfn.to_s }
      end
    end

    # BEHOENPC SAVE finds the visit through BEHOENCX FETCH, which matches the
    # patient's visit at that location and service category within 60 minutes
    # of the datetime sent (FNDVIS), and opens one only when none matches. The
    # double keys visits the same way, so a bare save and the POV save that
    # follows it answer the same visit ien, and only a save more than an hour
    # from any visit of the patient's at that location and category gets the
    # next one.
    VISIT_WINDOW = 60 * 60

    def self.default_save(state)
      lambda do |dfn, location_ien:, datetime:, service_category:, diagnoses: [], **_|
        state[:visits] ||= []
        at = save_time(datetime)
        found = state[:visits].find do |v|
          v[:dfn] == dfn.to_s && v[:location] == location_ien.to_s && v[:category] == service_category.to_s &&
            (v[:at] - at).abs <= VISIT_WINDOW
        end
        found ||= { dfn: dfn.to_s, location: location_ien.to_s, category: service_category.to_s, at: at,
                    ien: (state[:visit] += 1) - 1 }.tap { |v| state[:visits] << v }
        linked = Array(diagnoses).map do |d|
          link = state.delete(:pov_problem_link) || (state[:problem] += 1) - 1
          { ien: (state[:pov] += 1) - 1, icd: d[:icd], snomed: d[:snomed], problem_ien: link }
        end
        { success: true, raw: "0", visit_ien: found[:ien], diagnoses: linked, procedures: [], health_factors: [],
          provider: { duz: PROVIDER_DUZ, primary: true, pre_existing: false }, not_filed: [], unattributed: [] }
      end
    end

    # A save's datetime as a Time: a Time, a Date (midnight), or a FileMan
    # date-time string 3YYMMDD.HHMM[SS].
    def self.save_time(datetime)
      case datetime
      when Time then datetime
      when Date then datetime.to_time
      else
        m = datetime.to_s.match(/\A(\d{3})(\d{2})(\d{2})(?:\.(\d{2})?(\d{2})?(\d{2})?)?\z/)
        raise ArgumentError, "not a FileMan date-time: #{datetime.inspect}" unless m

        Time.new(m[1].to_i + 1700, m[2].to_i, m[3].to_i, m[4].to_i, m[5].to_i, m[6].to_i)
      end
    end

    def self.default_add(state)
      lambda do |_dfn, problem|
        ien = (state[:problem] += 1) - 1
        fm = state[:fileman]
        icd_ien = icd_diagnosis_ien(fm, problem[:icd_code].to_s)
        fm["9000011"] ||= {}
        fm["9000011"][ien.to_s] = { ".01" => icd_ien.to_s }
        { success: true, ien: ien, raw: "" }
      end
    end

    def self.default_delete(state)
      lambda do |_dfn, ien, reason:|
        fm = state[:fileman]
        table = fm["9000011"] ||= {}
        entry = table[ien.to_s]
        return { success: false, ien: ien } if entry.nil?
        raise ArgumentError, "delete reason must be non-empty" if reason.to_s.empty?

        entry[".12"] = "D"
        { success: true, ien: ien }
      end
    end

    # PROBLEM .01 points at ICD DIAGNOSIS (#80); match the code filed, including
    # RPMS's trailing-dot spelling for codes without a subdivision.
    def self.icd_diagnosis_ien(fm, code)
      table = fm.fetch("80", {})
      pair = table.find { |_, fields| fields[".01"].to_s == code }
      return pair.first if pair

      if !code.include?(".")
        dotted = "#{code}."
        pair = table.find { |_, fields| fields[".01"].to_s == dotted }
        return pair.first if pair
      end

      raise ArgumentError, "fake twin has no ICD DIAGNOSIS (#80) entry for #{code.inspect}"
    end

    def self.default_measurement_add(state)
      lambda do |_dfn, visit_ien, measurement_type, value, units:, qualifier: nil|
        fm = state[:fileman]
        type_abbrev = measurement_type.to_s
        type_row = fm["9999999.07"].find { |_ien, fields| fields[".01"] == type_abbrev }
        unless type_row
          return { success: false, ien: nil, raw: "-1087^The specified measurement type is invalid." }
        end

        type_ien, = type_row
        ien = (state[:measurement] += 1) - 1
        fm["9000010.01"][ien.to_s] = { ".01" => type_ien, ".02" => _dfn.to_s, ".03" => visit_ien.to_s,
                                       ".04" => value.to_s }
        { success: true, ien: ien, raw: ien.to_s }
      end
    end

    def self.default_clinic_stops(fm)
      -> { fm["40.7"].map { |ien, f| { id: ien.to_i, name: f[".01"], code: f["1"], inactive_date: nil } } }
    end

    def self.default_list_all(fm)
      lambda do |file:, fields:, iens: nil, part: nil, xref: "B", page: 500, **_|
        entries(fm, file, fields, part, xref, iens: iens)
      end
    end

    def self.default_lister(fm)
      lambda do |file:, fields: nil, part: nil, xref: nil, iens: nil, **_|
        { entries: entries(fm, file, fields, part, xref || "B", iens: iens), more: nil, error: false, data: true }
      end
    end

    def self.default_gets_entry(fm, state = nil)
      lambda do |file:, iens:, fields:, flags: "", **_|
        entry = entry_for_iens(fm, file.to_s, iens.to_s)
        return { fields: {}, error: true, malformed: false } if entry.nil?

        wanted = field_list(fields)
        fields_out =
          if file.to_s == "2"
            patient_gets_fields(wanted, entry, file)
          elsif file.to_s == "9000010.09"
            vlab_gets_fields(wanted, entry, file)
          else
            got = entry.select { |field, _| wanted.include?(field) }
            got.to_h { |field, v| [ field, { internal: v, external: external(file, field, v) } ] }
          end
        if state && file.to_s == "9000010.09"
          state.fetch(:vlab_spoofs, {}).each do |field, internal|
            next unless wanted.include?(field)

            fields_out[field] = { internal: internal, external: internal.to_s }
          end
          state.fetch(:vlab_gets_spoofs, {}).each do |field, internal|
            fields_out[field] = { internal: internal, external: internal.to_s } if wanted.include?(field)
          end
          state.fetch(:vlab_missing_gets_fields, []).each do |field|
            fields_out.delete(field)
          end
        end
        { fields: fields_out, error: false, malformed: false }
      end
    end

    # Live DDR GETS on V LAB (#9000010.09) returns every requested field,
    # including one the filer never stored as present with internal "" and
    # external "" (e.g. a blank RESULTS read-back for .04).
    def self.vlab_gets_fields(wanted, entry, file)
      wanted.to_h do |field|
        v = entry[field]
        if v.nil?
          [ field, { internal: "", external: "" } ]
        else
          [ field, { internal: v, external: external(file, field, v) } ]
        end
      end
    end

    # Live DDR GETS on PATIENT (#2) returns every requested field, including
    # unset ones as empty internal/external rows.
    def self.patient_gets_fields(wanted, entry, file)
      wanted.to_h do |field|
        v = entry[field]
        if v.nil?
          [ field, { internal: "", external: "" } ]
        else
          [ field, { internal: v, external: external(file, field, v) } ]
        end
      end
    end

    # GETS^DIQ's external form for the fields the seeder reads back: FileMan
    # dates as "MON DD, YYYY", the PATIENT sex set by its name, pointers by
    # the pointed-to .01.
    def self.fm_date_external(value)
      v = value.to_i
      year = (v / 10_000) + 1700
      month = (v / 100) % 100
      day = v % 100
      return value.to_s unless Date.valid_date?(year, month, day)

      Date.new(year, month, day).strftime("%b %d, %Y").upcase
    end

    def self.external(file, field, value)
      case [ file.to_s, field ]
      when [ "2", ".03" ] then fm_date_external(value)
      when [ "2", ".02" ] then { "F" => "FEMALE", "M" => "MALE", "U" => "UNKNOWN" }.fetch(value, value)
      when [ "2", ".351" ] then fm_date_external(value)
      when [ "9000001", "1111" ] then fileman.dig("9999999.25", value.to_s, ".01") || value
      when [ "9000010.01", ".01" ] then fileman.dig("9999999.07", value.to_s, ".01") || value
      when [ "9000010.01", ".02" ] then fileman.dig("2", value.to_s, ".01") || value
      else value
      end
    end

    def self.default_filer(state)
      lambda do |mode:, rows:, iens: {}, flags: "", **_|
        apply_filer(state, mode: mode, rows: rows, iens: iens)
      end
    end

    def self.default_date_of_death(fm)
      lambda do |dfn|
        entry = entry_for_iens(fm, "2", "#{Integer(dfn)},")
        return nil if entry.nil?

        internal = entry[".351"]
        return nil if internal.nil? || internal.to_s.strip.empty? || internal.to_i.zero?

        digits = internal.to_s[/\A\d{7}/]
        return nil if digits.nil?

        v = digits.to_i
        Date.new((v / 10_000) + 1700, (v / 100) % 100, v % 100)
      end
    end

    def self.default_site_parameters(fm)
      lambda do |location: nil|
        div_ien = location.nil? ? DIVISION[:ien] : Integer(location)
        entry = fm.fetch("90241.02", {})[div_ien.to_s]
        return [] if entry.nil?

        loc = { ien: div_ien, name: DIVISION[:name] }
        tax_ien = entry[".05"].to_s
        tax = if tax_ien.empty?
                nil
        else
                { ien: tax_ien.to_i, name: fm.dig("9002226", tax_ien, ".01").to_s }
        end
        [ { ien: div_ien, location: loc, home_location: nil, community_taxonomy: tax, eiss: entry[".04"].to_s == "Y" } ]
      end
    end

    # ADD/EDIT through DDR FILER: mutates +state+[:fileman] and answers the
    # rpms-rpc result shape (+n, placeholders and DINUM pins from +iens:+).
    def self.apply_filer(state, mode:, rows:, iens: {})
      fm = state[:fileman]
      pins = iens.transform_keys(&:to_i).transform_values(&:to_s)
      if mode.to_s.upcase == "ADD" && pins.any?
        refuse = dinum_add_refusal(fm, rows, pins)
        return refuse if refuse
      end
      resolved = {}
      rows.each do |row|
        file = row[:file].to_s
        field = row[:field].to_s
        row_iens = row[:iens].to_s
        value = row[:value].to_s
        if file == "9000010.09" && state[:vlab_spoofs].key?(field)
          value = state[:vlab_spoofs][field].to_s
        end
        entry_key, placeholder, resolved_ien = resolve_filer_iens(row_iens, pins, resolved, fm, file)
        resolved[placeholder] = resolved_ien if placeholder
        fm[file] ||= {}
        fm[file][entry_key] ||= {}
        fm[file][entry_key][field] = value
      end
      { success: true, iens: resolved, errors: [] }
    end

    # UPDATE^DIE refuses ADD when a DINUM pin names an entry that already exists.
    def self.dinum_add_refusal(fm, rows, pins)
      pins.each_value do |pinned|
        key = pinned.to_s
        rows.map { |r| r[:file].to_s }.uniq.each do |file|
          next unless rows.any? { |r| r[:file].to_s == file && r[:iens].to_s.match?(/\A\+\d+,\z/) }

          table = fm[file] ||= {}
          next unless table.key?(key) || table.key?("#{key},")

          existing = table[key] || table["#{key},"]
          label = existing&.fetch(".01", key) || key
          return { success: false, iens: {}, errors: [ "cannot ADD onto existing entry #{key} (#{label})" ] }
        end
      end
      nil
    end

    def self.resolve_filer_iens(row_iens, pins, resolved, fm, file)
      parts = row_iens.split(",").reject(&:empty?)
      built = parts.map do |part|
        if part.start_with?("+") && (n = part[1..].to_i).positive?
          pin = pins[n] || resolved[n]&.to_s
          pin ||= allocate_ien(fm, file, parts)
          pin
        else
          part
        end
      end
      placeholder = parts.first&.match(/\A\+(\d+)\z/)&.then { |m| m[1].to_i }
      key = if built.empty?
              ""
      elsif built.size > 1
              "#{built.join(',')},"
      else
              built.first.to_s
      end
      resolved_ien = built.first.to_s
      [ key, placeholder, resolved_ien ]
    end

    def self.allocate_ien(fm, file, iens_parts)
      table = fm[file] ||= {}
      if iens_parts.size > 1
        parent = "#{iens_parts[1..].join(',')},"
        siblings = table.keys.select { |k| k.end_with?(parent) }
        next_n = siblings.map { |k| k.split(",").first.to_i }.max.to_i + 1
        next_n.to_s
      else
        numeric = table.keys.map { |k| k.to_s.delete_suffix(",").split(",").first.to_i }.select(&:positive?)
        (numeric.max || 0) + 1
      end
    end

    def self.entry_for_iens(fm, file, iens)
      table = fm.fetch(file, {})
      candidates = [ iens, iens.delete_suffix(","), iens.sub(/\A(,+)/, '\1') ].uniq
      candidates.each do |key|
        entry = table[key]
        return entry if entry
      end
      nil
    end

    # LIST^DIC "IP" packed rows: [{ ien:, pieces: [...] }] in xref order.
    #
    # +part+ on B/C (and other indexed xrefs): only entries whose indexed value
    # starts with +part+. On "#" (IEN order) +part+ is an exclusive starting
    # point passed to LIST^DIC as PART: entries whose top-level IEN (the first
    # piece of a subfile key) is numerically greater than +part+ — never an
    # equality match. Live twin evidence (DDR LISTER / list_all): COMMUNITY
    # 9999999.05 with xref "#", part "22224" answered only IEN 22225, not 22224;
    # TAXONOMY 9002226 with part "3472" (the last entry) answered []; BGP SITE
    # PARAMETERS 90241.02 with part "7819" (the only entry) answered []. With
    # xref "#" and no +part+, all entries in scope are returned.
    #
    # The row shape is the wire's:
    # with a leading "@" in FIELDS the pieces are the requested fields alone;
    # without it LIST^DIC packs the default columns first — the indexed value
    # when the index is not the .01 (the IEN for "#"), then the .01 — and the
    # requested fields after them. A reader that omits "@" and takes piece 1
    # for its first field reads the wrong column, as it would on the twin.
    # Subfile keys in +fm+ are full iens ("1,7,"); the lister's +ien+ is the
    # member's own piece ("1").
    def self.entries(fm, file, fields, part, xref, iens: nil)
      index_field = index_field_for(file, xref)
      wanted = field_list(fields)
      scope = fm.fetch(file.to_s) { raise RpmsRpc::Client::RpcError, "DDR LISTER could not list ##{file}" }
      scope = scope.select { |key, _| subfile_key_matches?(key, iens) } unless iens.to_s.empty?
      scope
        .select { |key, f| entry_matches_part?(key, f, part, xref, index_field) }
        .map do |ien, f|
          wire_ien = ien.to_s.include?(",") ? ien.to_s.split(",").first : ien.to_s
          requested = wanted.map { |w| f[w].to_s }
          cols_ien = ien.to_s.include?(",") ? wire_ien : ien
          { ien: wire_ien,
            pieces: (packed_fields?(fields) ? [] : default_columns(cols_ien, f, index_field)) + requested }
        end
    end

    def self.entry_matches_part?(key, fields, part, xref, index_field)
      return true if part.nil?

      if xref.to_s == "#"
        top_ien = key.to_s.include?(",") ? key.to_s.split(",").first.to_i : key.to_s.to_i
        return top_ien > part.to_i
      end

      return true if index_field.nil?

      fields[index_field].to_s.start_with?(part.to_s)
    end

    def self.index_field_for(file, xref)
      return ".08" if file.to_s == "9999999.05" && xref.to_s == "C"
      return "51" if file.to_s == "60" && xref.to_s == "D"

      { "B" => ".01", "C" => ".02", "#" => nil }.fetch(xref.to_s) { ".01" }
    end

    def self.subfile_key_matches?(key, parent_iens)
      parent = parent_iens.to_s
      return true if parent.empty?

      parent = parent.end_with?(",") ? parent : "#{parent},"
      key.end_with?(parent) || key == parent.delete_suffix(",")
    end

    def self.default_columns(ien, f, index_field)
      case index_field
      when nil then [ ien.to_s, f[".01"].to_s ]
      when ".01" then [ f[".01"].to_s ]
      else [ f[index_field].to_s, f[".01"].to_s ]
      end
    end

    def self.packed_fields?(fields) = fields.to_s.split(";").first == "@"

    def self.field_list(fields)
      fields.to_s.split(";").map { |f| f.sub(/[IE]+\z/, "") }.reject { |f| f.empty? || f == "@" }
    end

    def self.fm_date(date)
      date = Date.parse(date.to_s) unless date.respond_to?(:year)
      ((date.year - 1700) * 10_000) + (date.month * 100) + date.day
    end
  end
end
