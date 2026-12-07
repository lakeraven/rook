# frozen_string_literal: true

require_relative "crs_twin"

module ParityHarness
  # Files the parity A1c laboratory test and, when it is not already one, a
  # member of the site's DM AUDIT HGB A1C TAX on the twin (rook#189). Every
  # write is a FileMan filing. The reads that decide what to file all happen
  # before the first write, and each write is read back through the same
  # field comparison. A refused filing or a read that does not show what was
  # filed raises SetupFailed and nothing further is sent.
  #
  # The taxonomy and the LOINC already exist on the twin. This run never
  # creates either one: an absent or duplicated taxonomy, or an absent LOINC,
  # is a failed setup.
  class LabTaxonomySetup
    class SetupFailed < StandardError; end

    TEST_NAME = "ZZROOKPARITY HGB A1C"
    PRINT_NAME = "ZZROOKPARITY A1C"
    TAXONOMY_NAME = "DM AUDIT HGB A1C TAX"
    LOINC = "4548-4"

    # LAB LOINC (#95.3) stores .01 CODE as the LOINC number without its check
    # digit, and that value is the DINUM. The B index is on .01, so the entry
    # for 4548-4 is looked up as "4548".
    LOINC_NUMBER = LOINC.split("-", 2).first

    # HIGHEST URGENCY (#17) points at COLLECTION SAMPLE URGENCY (#62.05).
    # ROUTINE is IEN 9 on the twin. The tests pin "9", and the double has no
    # #62.05, so the urgency is this constant rather than a lookup.
    ROUTINE_URGENCY = "9"

    LAB_FILE = "60"
    TAXONOMY_FILE = "9002228"
    MEMBER_FILE = "9002228.02101"
    LOINC_FILE = "95.3"

    TYPE_INPUT = "I"
    SUBSCRIPT_CHEMISTRY = "CH"

    def initialize(twin)
      @twin = twin
    end

    # @return [Hash] test_ien, taxonomy_ien, and created (test, member)
    def run
      @twin.as_operator do
        plan = survey
        created = file_what_is_missing(plan)
        { test_ien: plan.fetch(:test_ien), taxonomy_ien: plan.fetch(:taxonomy_ien), created: created }
      end
    end

    private

    # Reads, in order, and the refusals that must precede every write. The
    # lab taxonomy and the LOINC are stock: missing or, for the taxonomy,
    # duplicated is a refusal, and neither is created. Two laboratory tests
    # of the harness name, a harness test whose filed fields are not the ones
    # this run would write, a print name another test already holds, and a
    # second taxonomy member pointing at the harness test are refused here.
    def survey
      taxonomy_ien = surveyed_taxonomy
      loinc_ien = surveyed_loinc
      test_ien = surveyed_test(loinc_ien)
      member = surveyed_member?(taxonomy_ien, test_ien)
      { taxonomy_ien: taxonomy_ien, loinc_ien: loinc_ien, test_ien: test_ien, member: member }
    end

    def file_what_is_missing(plan)
      { test: file_test(plan), member: file_member(plan) }
    end

    # Exact name on the B index. Absent or two exact matches: refuse. The
    # taxonomy is the site's; this run does not file one.
    def surveyed_taxonomy
      found = exact_entry(TAXONOMY_FILE, "B", TAXONOMY_NAME)
      raise SetupFailed, "no LAB TAXONOMY #{TAXONOMY_NAME} on the twin" unless found

      Integer(found[:ien])
    end

    # The 95.3 entry whose .01 is the LOINC number without the check digit.
    def surveyed_loinc
      found = exact_entry(LOINC_FILE, "B", LOINC_NUMBER)
      raise SetupFailed, "no LOINC #{LOINC} in file #{LOINC_FILE}" unless found

      Integer(found[:ien])
    end

    # Present: every field this run files must already be that value, including
    # IHS LOINC (#999999902) pointing at the 95.3 entry. Absent: the print
    # name must not already be held on the D index (field 51).
    def surveyed_test(loinc_ien)
      found = exact_entry(LAB_FILE, "B", TEST_NAME)
      if found
        require_internal(
          "laboratory test #{TEST_NAME}",
          file: LAB_FILE, ien: found[:ien], expected: test_values(loinc_ien)
        )
        return Integer(found[:ien])
      end

      refuse_taken_print_name
      nil
    end

    # PRINT NAME (#51) is indexed by D. A laboratory test that does not yet
    # exist cannot take a print name another file-60 entry already holds.
    def refuse_taken_print_name
      holder = exact_entry(LAB_FILE, "D", PRINT_NAME, field: "51")
      return if holder.nil?

      raise SetupFailed, "print name #{PRINT_NAME} is already held by laboratory test #{holder[:ien]}"
    end

    # Subfile 9002228.02101 under the taxonomy. .01 is the LAB TEST pointer;
    # list_all answers that internal value. One member pointing at the harness
    # test means it is already on the taxonomy. Two is a refusal. Other
    # members of the site taxonomy are left as they stand.
    def surveyed_member?(taxonomy_ien, test_ien)
      parent = ",#{taxonomy_ien},"
      rows = RpmsRpc::DdrFileman.list_all(file: MEMBER_FILE, fields: "@;.01", iens: parent, xref: "#")
      return false if test_ien.nil?

      hits = rows.select { |entry| entry[:pieces].to_a.first.to_s == test_ien.to_s }
      raise SetupFailed, "duplicate taxonomy member for laboratory test #{TEST_NAME}" if hits.size > 1

      !hits.empty?
    end

    def file_test(plan)
      return false if plan[:test_ien]

      plan[:test_ien] = add_test(plan[:loinc_ien])
      true
    end

    def add_test(loinc_ien)
      iens = "+1,"
      rows = [
        row(LAB_FILE, ".01", iens, TEST_NAME),
        row(LAB_FILE, "3", iens, TYPE_INPUT),
        row(LAB_FILE, "4", iens, SUBSCRIPT_CHEMISTRY),
        row(LAB_FILE, "17", iens, ROUTINE_URGENCY),
        row(LAB_FILE, "51", iens, PRINT_NAME),
        row(LAB_FILE, "999999902", iens, loinc_ien.to_s)
      ]
      result = file_rows("laboratory test #{TEST_NAME}", mode: "ADD", rows: rows)
      ien = new_ien(result, "laboratory test #{TEST_NAME}")
      require_internal(
        "laboratory test #{TEST_NAME}",
        file: LAB_FILE, ien: ien, expected: test_values(loinc_ien)
      )
      Integer(ien)
    end

    def test_values(loinc_ien)
      {
        ".01" => TEST_NAME,
        "3" => TYPE_INPUT,
        "4" => SUBSCRIPT_CHEMISTRY,
        "17" => ROUTINE_URGENCY,
        "51" => PRINT_NAME,
        "999999902" => loinc_ien.to_s
      }
    end

    def file_member(plan)
      return false if plan[:member]

      add_member(plan[:taxonomy_ien], plan[:test_ien])
      true
    end

    def add_member(taxonomy_ien, test_ien)
      parent = ",#{taxonomy_ien},"
      iens = "+1#{parent}"
      rows = [ row(MEMBER_FILE, ".01", iens, test_ien.to_s) ]
      result = file_rows("taxonomy member #{TEST_NAME}", mode: "ADD", rows: rows)
      sub = member_sub_ien(result, parent, test_ien)
      require_internal(
        "taxonomy member #{TEST_NAME}",
        file: MEMBER_FILE, ien: sub, parent: parent, expected: { ".01" => test_ien.to_s }
      )
    end

    # The filer resolves "+1" to the new sub-IEN: the first piece of the
    # resolved value, which already includes the parent when the reply is a
    # full IENS. With no resolved IEN, the member is the subfile row whose
    # .01 equals the laboratory test on a lister read with no PART.
    def member_sub_ien(result, parent, test_ien)
      resolved = result.fetch(:iens, {}).to_h
      sub = (resolved[1] || resolved["1"]).to_s.split(",").first.to_s
      return sub unless sub.empty?

      found = RpmsRpc::DdrFileman.list_all(file: MEMBER_FILE, fields: "@;.01", iens: parent, xref: "#")
        .find { |entry| entry[:pieces].to_a.first.to_s == test_ien.to_s }
      raise SetupFailed, "taxonomy member #{TEST_NAME} could not be read" unless found

      found[:ien].to_s
    end

    # A prefix read also answers a longer value. The entry used is the single
    # one whose indexed value is exactly +value+. Two exact matches are a
    # refusal. The taxonomy, the LOINC number, the laboratory test and the
    # print name are all looked up through here.
    def exact_entry(file, xref, value, field: ".01")
      matches = RpmsRpc::DdrFileman.list_all(file: file, fields: "@;#{field}", part: value, xref: xref)
        .select { |entry| entry[:pieces].first == value }
      raise SetupFailed, "duplicate entry for #{value}" if matches.size > 1

      matches.first
    end

    # Read one known entry and require these internal values. +ien+ is the
    # entry's own IEN. +parent+ is the subfile iens (",<parent>,") for a
    # member, and the GETS ENTRY IENS is then "<sub>,<parent>". A nil reply,
    # an error, or a missing or different field raises SetupFailed.
    def require_internal(what, file:, expected:, ien:, parent: nil)
      got = read_internal(file, entry_iens(ien, parent), expected.keys)
      raise SetupFailed, "#{what} could not be read" if got.nil? || got[:error]

      expected.each do |field, wanted|
        actual = got[:fields].to_h.dig(field, :internal)
        raise SetupFailed, "#{what} #{field} is missing, not #{wanted}" if actual.nil?

        actual = actual.to_s
        wanted = wanted.to_s
        next if actual == wanted

        raise SetupFailed, "#{what} #{field} is #{actual.inspect}, not #{wanted}"
      end
    end

    def entry_iens(ien, parent)
      parent.nil? ? "#{Integer(ien)}," : "#{ien}#{parent}"
    end

    def read_internal(file, iens, fields)
      RpmsRpc::DdrFileman.gets_entry(file: file, iens: iens, fields: fields.join(";"), flags: "I")
    end

    def new_ien(result, what)
      resolved = result.fetch(:iens, {}).to_h
      ien = (resolved[1] || resolved["1"]).to_s.split(",").first.to_s
      raise SetupFailed, "#{what} could not be read" if ien.empty?

      ien
    end

    def file_rows(what, mode:, rows:, iens: {})
      result = RpmsRpc::DdrFileman.filer(mode: mode, rows: rows, iens: iens)
      raise SetupFailed, "#{what} filer refused: #{describe(result)}" unless result && result[:success]

      result
    end

    def row(file, field, iens, value)
      { file: file, field: field, iens: iens, value: value }
    end

    def describe(result)
      return "no reply" if result.nil?

      parts = Array(result[:errors]).map(&:to_s).reject(&:empty?)
      parts += result.values_at(:error, :message, :raw).compact.map(&:to_s).reject(&:empty?)
      parts.empty? ? result.inspect : parts.join(" ")
    end
  end
end
