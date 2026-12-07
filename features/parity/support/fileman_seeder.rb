# frozen_string_literal: true

require "date"
require_relative "crs_twin"

module ParityHarness
  # Seeds canonical RPMS records into the CRS twin (#99 P2, rook#142) through
  # rpms-rpc's symbolic APIs over stock RPCs, and through nothing else:
  # Registration.register (AGG ADD NEW PATIENT) as the registration persona,
  # Encounter.save (BEHOENPC SAVE) and Problem.add (BGOPROB SET) as the
  # provider, DDR FILER for a problem's DATE ENTERED on the disposable twin,
  # and DDR reads for lookups and read-back. Lakeraven authors no M and
  # the harness runs no direct-mode M, so FileMan's input transforms and
  # cross-references fire inside RPMS's own entry points and BGP sees real PCC
  # data.
  #
  # Every seed that is refused, or that names something the twin does not
  # have, raises SeedRejected and sends nothing after it — a rejected seed
  # must never look planted.
  #
  # A purpose of visit seeded here is also a problem-list entry: BEHOENPC SAVE
  # reuses or files the problem for the diagnosis's SNOMED concept (that is how
  # RPMS EHR data looks), so seed_pov reports the problem it was linked to.
  class FilemanSeeder
    class SeedRejected < StandardError; end

    PATIENT_PREFIX = "ZZROOKPARITY,"
    NARRATIVE = "ROOK PARITY SEED"

    BENEFICIARY_FILE = "9999999.25"
    COMMUNITY_FILE = "9999999.05"
    HOSPITAL_LOCATION_FILE = "44"
    PATIENT_FILE = "2"
    ICD_FILE = "80"
    ID_FORMAT = /\A[A-Z0-9]+(-[A-Z0-9]+)*\z/
    IHS_PATIENT_FILE = "9000001"

    def initialize(twin)
      @twin = twin
      @visits = {}
    end

    # @return [Integer] DFN of the created patient
    def seed_patient(id:, sex:, dob:, beneficiary: "01", community: nil)
      # AG files the name stripped and upper-cased; an id in any other form would
      # pass the exact-name review and then file a second chart.
      raise SeedRejected, "patient id #{id.inspect} must be upper-case letters and digits, with single hyphens between" unless id.to_s.match?(ID_FORMAT)

      @twin.as_registration do
        # Synthetic patients carry no SSN; AG wants the reason instead
        # (N: no SSN assigned).
        attrs = { name: PATIENT_PREFIX + id, sex: sex, dob: dob, no_ssn_reason: "N",
                  # Harness patients share a surname and dates of birth, which AG's name/DOB
                  # lookup reports as candidates. The override stands on the exact-name review
                  # below: an id already on the twin never reaches the add.
                  allow_duplicate: true,
                  classification: lookup_ien(BENEFICIARY_FILE, "C", beneficiary, "beneficiary code") }
        if community.to_s.empty?
          # no community, so no history entry for it
        else
          attrs[:community_ien] = lookup_ien(COMMUNITY_FILE, "B", community.to_s, "community")
          attrs[:community_since] = :birth
        end

        reject_existing_patient(attrs[:name])

        result = RpmsRpc::Registration.register(attrs)
        raise SeedRejected, "registration of #{attrs[:name]} had no reply" if result.nil?
        raise SeedRejected, "registration of #{attrs[:name]} refused: #{describe(result)}" unless result[:success]

        Integer(result.fetch(:dfn))
      end
    end

    # @return [Integer] visit IEN. service_category: "A" ambulatory, "H"
    # hospitalization, ...; clinic: RPMS clinic stop code. The visit goes at the
    # location that carries the stop; the harness creates no locations.
    def seed_visit(dfn:, date:, service_category: "A", clinic: "01")
      @twin.as_provider do |cia|
        visit = { dfn: Integer(dfn), location_ien: location_for_clinic(clinic.to_s, date), datetime: fm_datetime(date),
                  service_category: service_category, provider_duz: cia.duz }
        result = save_encounter(visit, [])
        raise SeedRejected, "visit for clinic #{clinic} refused: #{describe(result)}" unless result[:success]

        ien = Integer(result.fetch(:visit_ien))
        @visits[ien] = visit
        ien
      end
    end

    # Adds a purpose of visit to a visit this seeder opened.
    # @return [Hash] { ien:, problem_ien: } the V POV and the problem-list entry
    # BEHOENPC linked it to
    def seed_pov(visit_ien:, dfn:, icd_code:, snomed_ct:)
      visit = @visits[Integer(visit_ien)]
      raise SeedRejected, "visit #{visit_ien} was not seeded by this seeder" if visit.nil?
      raise SeedRejected, "visit #{visit_ien} belongs to patient #{visit[:dfn]}, not #{dfn}" unless visit[:dfn] == Integer(dfn)

      @twin.as_provider do
        require_icd(icd_code)
        diagnosis = { icd: icd_code, snomed: snomed_ct.to_s, narrative: NARRATIVE, primary: true }
        result = save_encounter(visit, [ diagnosis ])
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} refused: #{describe(result)}" unless result[:success]

        unless Integer(result[:visit_ien].to_s, exception: false) == Integer(visit_ien.to_s)
          raise SeedRejected, "POV #{icd_code} was saved onto visit #{result[:visit_ien].inspect}, not visit #{visit_ien}"
        end

        filed = Array(result[:diagnoses]).first
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} was not read back" if filed.nil?
        # BEHOENPC files the ICD the SNOMED concept maps to, so a different code
        # back is a POV that is not the one asked for.
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} filed as #{filed[:icd]}" unless filed[:icd].to_s == icd_code
        raise SeedRejected, "POV #{icd_code} on visit #{visit_ien} has no problem-list link" if filed[:problem_ien].to_s.empty?

        { ien: Integer(filed.fetch(:ien)), problem_ien: Integer(filed.fetch(:problem_ien)) }
      end
    end

    # status: a name BGOPROB SET files ("Chronic", "Inactive", "Episodic", ...).
    # onset nil = omit. entered is DATE ENTERED (.08): a Date, filed through
    # DDR FILER after Problem.add and read back. RPMS numbers the problem itself.
    # @return [Integer] problem IEN
    def seed_problem(dfn:, icd_code:, snomed_ct:, entered:, status: "Chronic", onset: nil)
      unless entered.instance_of?(Date)
        raise ArgumentError, "problem entered #{entered.inspect} is not a Date"
      end

      @twin.as_provider do |cia|
        require_icd(icd_code)
        problem = { snomed_ct: snomed_ct.to_s, icd_code: icd_code, description: NARRATIVE,
                    location_ien: cia.division.fetch(:ien), status: status }
        problem[:onset_date] = onset.strftime("%m/%d/%Y") if onset

        result = RpmsRpc::Problem.add(Integer(dfn), problem)
        raise SeedRejected, "problem #{icd_code} for patient #{dfn} refused: #{describe(result)}" unless result && result[:success]

        ien = Integer(result.fetch(:ien))
        file_date_entered(ien, entered)
        ien
      end
    end

    # Reads the patient back through DDR GETS ENTRY DATA.
    # @return [Hash] { name:, sex:, dob: (Date), beneficiary_ien: }
    def show(dfn)
      @twin.as_registration do
        patient = gets(PATIENT_FILE, dfn, ".01;.02;.03")
        ihs = gets(IHS_PATIENT_FILE, dfn, "1111")
        { name: patient.dig(".01", :internal), sex: patient.dig(".02", :internal),
          dob: fm_to_date(patient.dig(".03", :internal)),
          beneficiary_ien: ihs.dig("1111", :internal).to_s.to_i }
      end
    end

    # FileMan internal date: (year-1700)*10000 + month*100 + day.
    def fm_date(date)
      ((date.year - 1700) * 10_000) + (date.month * 100) + date.day
    end

    # Visit date-times want a time; noon keeps the day unambiguous.
    def fm_datetime(date)
      "#{fm_date(date)}.12"
    end

    private

    def fm_to_date(internal)
      value = Integer(internal.to_s[/\A\d{7}/] || raise(SeedRejected, "not a FileMan date: #{internal.inspect}"))
      Date.new((value / 10_000) + 1700, (value / 100) % 100, value % 100)
    end

    # DATE ENTERED (.08) is not an argument of Problem.add. File it on the
    # problem Problem.add just created, still as the provider, then read it
    # back. A nil reply or success: false names the IEN, the entered date,
    # and the errors. An unreadable entry or a different date names both dates.
    def file_date_entered(ien, entered)
      filed = RpmsRpc::DdrFileman.filer(
        mode: "EDIT",
        rows: [ { file: "9000011", field: ".08", iens: "#{ien},", value: fm_date(entered).to_s } ]
      )
      if filed.nil? || filed[:success] == false
        errors = filed.nil? ? "no reply" : Array(filed[:errors]).inspect
        raise SeedRejected, "problem #{ien} date entered #{entered.iso8601} refused: #{errors}"
      end

      read_back = date_entered_on(ien)
      return if read_back == entered

      shown = read_back.nil? ? "unreadable" : read_back.iso8601
      raise SeedRejected, "problem #{ien} date entered #{entered.iso8601} read back as #{shown}"
    end

    def date_entered_on(ien)
      entry = RpmsRpc::DdrFileman.gets_entry(file: "9000011", iens: "#{ien},", fields: ".08", flags: "I")
      return nil if entry.nil? || entry[:error]

      fields = entry[:fields]
      return nil unless fields.is_a?(Hash) && !fields.empty?

      internal = fields.dig(".08", :internal)
      return nil if internal.nil? || internal.to_s.empty?

      fm_to_date(internal)
    rescue SeedRejected
      nil
    end

    def save_encounter(visit, diagnoses)
      RpmsRpc::Encounter.save(visit[:dfn], location_ien: visit[:location_ien], datetime: visit[:datetime],
                              service_category: visit[:service_category], provider_duz: visit[:provider_duz],
                              diagnoses: diagnoses) || raise(SeedRejected, "Encounter.save had no reply")
    end

    # The harness's own identity review: PATIENT (#2) must not already hold
    # this exact name. A prefix read also answers longer ids (T10 for T1).
    def reject_existing_patient(name)
      found = RpmsRpc::DdrFileman.list_all(file: PATIENT_FILE, fields: "@;.01", part: name, xref: "B")
        .find { |e| e[:pieces].first == name }
      raise SeedRejected, "#{name} is already on the twin (patient #{found[:ien]}); not registering it again" if found
    end

    # ICD DIAGNOSIS (#80) must hold the code exactly. BEHOENPC SAVE files the
    # SNOMED concept's own code whatever is sent, and BGOPROB SET files an
    # unresolved one as .01 = -1, so the check comes before any write.
    def require_icd(code)
      found = RpmsRpc::DdrFileman.list_all(file: ICD_FILE, fields: "@;.01", part: code, xref: "B")
        .find { |e| e[:pieces].first == code }
      raise SeedRejected, "no ICD code #{code} on the twin" if found.nil?
    end

    # The IEN of the entry whose indexed value is exactly +value+; an unknown
    # value raises before anything is written.
    def lookup_ien(file, xref, value, what)
      fields = file == BENEFICIARY_FILE ? "@;.02" : "@;.01"
      entry = RpmsRpc::DdrFileman.list_all(file: file, fields: fields, part: value, xref: xref)
        .find { |e| e[:pieces].first == value }
      raise SeedRejected, "no #{what} #{value} on the twin" if entry.nil?

      Integer(entry[:ien])
    end

    # The first HOSPITAL LOCATION whose STOP CODE NUMBER (#8) is the clinic
    # stop carrying the code, of TYPE C (a clinic, BSDU.m:110), and active on the
    # visit's date.
    def location_for_clinic(code, date)
      stop = RpmsRpc::SchedulingSetup.clinic_stops.find { |s| s[:code].to_s == code && s[:inactive_date].nil? }
      raise SeedRejected, "no clinic stop #{code} on the twin" if stop.nil?

      location = RpmsRpc::DdrFileman.list_all(file: HOSPITAL_LOCATION_FILE, fields: "@;.01;2;8;2505;2506", xref: "#")
        .find do |e|
          e[:pieces][1] == "C" && e[:pieces][2].to_s == stop[:id].to_s && location_active?(e[:pieces][3], e[:pieces][4], fm_date(date))
        end
      raise SeedRejected, "no hospital location carries clinic stop #{code}; the harness creates none" if location.nil?

      Integer(location[:ien])
    end

    # The stock rule (BSDU.m:111): no INACTIVATE DATE, or one after the date, is
    # active; otherwise active only again from a REACTIVATE DATE not after it.
    def location_active?(inactivated, reactivated, on)
      return true if inactivated.to_s.empty? || inactivated.to_f > on

      !reactivated.to_s.empty? && reactivated.to_f <= on
    end

    def gets(file, dfn, fields)
      entry = RpmsRpc::DdrFileman.gets_entry(file: file, iens: "#{Integer(dfn)},", fields: fields, flags: "I")
      raise SeedRejected, "could not read ##{file} entry #{dfn}" if entry.nil? || entry[:error] || entry[:fields].empty?

      entry[:fields]
    end

    # One line naming why an rpms-rpc result says no.
    def describe(result)
      return "no reply" if result.nil?

      parts = result.values_at(:error, :message, :raw).compact.map(&:to_s).reject(&:empty?)
      parts << "not filed: #{result[:not_filed].inspect}" unless Array(result[:not_filed]).empty?
      parts.empty? ? result.inspect : parts.join(" ")
    end
  end
end
