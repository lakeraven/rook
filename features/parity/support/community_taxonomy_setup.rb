# frozen_string_literal: true

require "date"
require_relative "crs_twin"

module ParityHarness
  # Files the parity population's communities, a GPRA community taxonomy that
  # holds them, and the signed-on division's CRS site entry (rook#147). Every
  # write is a FileMan filing. The reads that decide what to file, including
  # the refusals, all happen before the first write. A refused filing raises
  # SetupFailed and nothing further is sent.
  class CommunityTaxonomySetup
    class SetupFailed < StandardError; end

    PREFIX = "ZZROOKPARITY "
    COMMUNITIES = [ "ZZROOKPARITY ALPHA", "ZZROOKPARITY BRAVO" ].freeze
    TAXONOMY_NAME = "ZZROOKPARITY GPRA COMMUNITIES"

    COMMUNITY_FILE = "9999999.05"
    TAXONOMY_FILE = "9002226"
    MEMBER_FILE = "9002226.02101"
    SITE_FILE = "90241.02"

    # Invented brief description. The taxonomy name is the identity; this is
    # only the text filed beside it.
    TAXONOMY_DESCRIPTION = "Parity GPRA communities"
    UNKNOWN_COMMUNITY = "UNKNOWN"

    def initialize(twin)
      @twin = twin
    end

    # @return [Hash] taxonomy_ien, site_ien, community_iens, and created
    def run
      @twin.as_operator do |cia|
        division = Integer(cia.division[:ien])
        plan = survey(division)
        created = file_what_is_missing(plan, cia.duz, division)
        { taxonomy_ien: plan.fetch(:taxonomy_ien), site_ien: division,
          community_iens: plan.fetch(:communities).to_h { |community| [ community[:name], community[:ien] ] },
          created: created }
      end
    end

    private

    # Reads, in order, and the refusals that must precede every write.
    # County and state come from the stock UNKNOWN community. A parity
    # community's seven-digit index that another community already holds, a
    # taxonomy of this name that does not point at the community file, and a
    # site entry that points at a different taxonomy are all refused here.
    def survey(division)
      county, place_state = unknown_county_and_state
      communities = surveyed_communities
      refuse_taken_indexes(communities)
      taxonomy_ien = surveyed_taxonomy
      members = taxonomy_ien.nil? ? [] : member_names(taxonomy_ien)
      site = surveyed_site(division)
      refuse_other_site_taxonomy(site, taxonomy_ien)
      { county: county, state: place_state, communities: communities, taxonomy_ien: taxonomy_ien,
        members: members, site: site }
    end

    def file_what_is_missing(plan, duz, division)
      communities = file_communities(plan)
      taxonomy = file_taxonomy(plan, duz)
      members = file_members(plan)
      { communities: communities, taxonomy: taxonomy, members: members }.merge(file_site(plan, division))
    end

    # COMMUNITY requires a county and a state. Both are copied from the stock
    # UNKNOWN community so an invented name never points at a real place.
    def unknown_county_and_state
      found = exact_entry(COMMUNITY_FILE, "B", UNKNOWN_COMMUNITY)
      raise SetupFailed, "no stock UNKNOWN community on the twin" unless found

      fields = read_fields(COMMUNITY_FILE, found[:ien], ".02;.03")
      county = fields.dig(".02", :internal).to_s
      place_state = fields.dig(".03", :internal).to_s
      raise SetupFailed, "UNKNOWN community has no county" if county.empty?
      raise SetupFailed, "UNKNOWN community has no state" if place_state.empty?

      [ county, place_state ]
    end

    # Codes run 901, 902, ... by position. The index is "9999" plus that code.
    def surveyed_communities
      COMMUNITIES.each_with_index.map do |name, offset|
        code = (901 + offset).to_s
        found = exact_entry(COMMUNITY_FILE, "B", name)
        { name: name, code: code, index: "9999#{code}", ien: (Integer(found[:ien]) if found) }
      end
    end

    # The community index is unique. A value the C index already holds for a
    # different entry is refused before any community is filed.
    def refuse_taken_indexes(communities)
      communities.each do |community|
        next if community[:ien]

        holder = exact_entry(COMMUNITY_FILE, "C", community[:index], field: ".08")
        next if holder.nil?

        raise SetupFailed, "STCTYCOM index #{community[:index]} (.08) is already held by community #{holder[:ien]}"
      end
    end

    # A taxonomy of this name must point at the community file. Anything else
    # is left as it stands.
    def surveyed_taxonomy
      found = exact_entry(TAXONOMY_FILE, "B", TAXONOMY_NAME)
      return nil unless found

      file = read_fields(TAXONOMY_FILE, found[:ien], ".15").dig(".15", :internal).to_s
      unless file == COMMUNITY_FILE
        raise SetupFailed, "taxonomy #{TAXONOMY_NAME} .15 is #{file.inspect}, not #{COMMUNITY_FILE}"
      end

      Integer(found[:ien])
    end

    # The site entry's key is the signed-on division. No fields back means
    # the division has no entry yet. A non-empty taxonomy pointer that is
    # not ours is another taxonomy: when ours does not exist yet, any
    # pointer is another taxonomy.
    def surveyed_site(division)
      got = RpmsRpc::DdrFileman.gets_entry(file: SITE_FILE, iens: "#{division},", fields: ".01;.04;.05", flags: "I")
      raise SetupFailed, "site parameters read for division #{division} had no reply" if got.nil?
      return nil if got[:fields].empty?
      raise SetupFailed, "site parameters read for division #{division} failed" if got[:error]

      { eiss: got[:fields].dig(".04", :internal).to_s, taxonomy: got[:fields].dig(".05", :internal).to_s }
    end

    def refuse_other_site_taxonomy(site, taxonomy_ien)
      return if site.nil?

      pointed = site[:taxonomy]
      return if pointed.empty?
      return if taxonomy_ien && pointed == taxonomy_ien.to_s

      raise SetupFailed, "site file #{SITE_FILE} points at taxonomy #{pointed}, not #{TAXONOMY_NAME}"
    end

    def file_communities(plan)
      plan[:communities].filter_map do |community|
        next if community[:ien]

        community[:ien] = add_community(community, plan[:county], plan[:state])
        community[:name]
      end
    end

    def add_community(community, county, place_state)
      iens = "+1,"
      rows = [
        row(COMMUNITY_FILE, ".01", iens, community[:name]),
        row(COMMUNITY_FILE, ".02", iens, county),
        row(COMMUNITY_FILE, ".03", iens, place_state),
        row(COMMUNITY_FILE, ".07", iens, community[:code]),
        row(COMMUNITY_FILE, ".08", iens, community[:index])
      ]
      file_rows("community #{community[:name]}", mode: "ADD", rows: rows)
      found = exact_entry(COMMUNITY_FILE, "B", community[:name])
      raise SetupFailed, "community #{community[:name]} was not read back on the B index" unless found

      Integer(found[:ien])
    end

    def file_taxonomy(plan, duz)
      return false if plan[:taxonomy_ien]

      plan[:taxonomy_ien] = add_taxonomy(duz)
      true
    end

    # Creator is the operator, so a later edit of this taxonomy is allowed.
    # The date is today's FileMan date. The file pointer is the community file.
    def add_taxonomy(duz)
      iens = "+1,"
      rows = [
        row(TAXONOMY_FILE, ".01", iens, TAXONOMY_NAME),
        row(TAXONOMY_FILE, ".02", iens, TAXONOMY_DESCRIPTION),
        row(TAXONOMY_FILE, ".05", iens, duz.to_s),
        row(TAXONOMY_FILE, ".09", iens, fm_date(Date.today).to_s),
        row(TAXONOMY_FILE, ".15", iens, COMMUNITY_FILE)
      ]
      file_rows("taxonomy #{TAXONOMY_NAME}", mode: "ADD", rows: rows)
      found = exact_entry(TAXONOMY_FILE, "B", TAXONOMY_NAME)
      raise SetupFailed, "taxonomy #{TAXONOMY_NAME} was not read back on the B index" unless found

      Integer(found[:ien])
    end

    # Members are filed only for communities not already on the taxonomy.
    # Low and high values are both the community name, which is how a
    # community member is stored.
    def file_members(plan)
      missing = COMMUNITIES.reject { |name| plan[:members].include?(name) }
      return [] if missing.empty?

      rows = missing.each_with_index.flat_map do |name, offset|
        iens = "+#{offset + 1},#{plan[:taxonomy_ien]},"
        [ row(MEMBER_FILE, ".01", iens, name), row(MEMBER_FILE, ".02", iens, name) ]
      end
      file_rows("taxonomy members", mode: "ADD", rows: rows)
      found = member_names(plan[:taxonomy_ien])
      missing.each do |name|
        raise SetupFailed, "taxonomy member #{name} was not read back" unless found.include?(name)
      end
      missing
    end

    # Absent: one ADD, with the new entry's key pinned to the division.
    # Present but missing the web-inclusion answer or the taxonomy pointer:
    # one EDIT of just those fields. Present and complete: nothing.
    def file_site(plan, division)
      site = plan[:site]
      if site.nil?
        add_site(division, plan[:taxonomy_ien])
        return { site: true, site_updated: false }
      end

      rows = site_edit_rows(site, division, plan[:taxonomy_ien])
      return { site: false, site_updated: false } if rows.empty?

      file_rows("site parameters for division #{division}", mode: "EDIT", rows: rows)
      require_site(division, plan[:taxonomy_ien])
      { site: false, site_updated: true }
    end

    def add_site(division, taxonomy_ien)
      iens = "+1,"
      rows = [
        row(SITE_FILE, ".01", iens, division.to_s),
        row(SITE_FILE, ".04", iens, "N"),
        row(SITE_FILE, ".05", iens, taxonomy_ien.to_s)
      ]
      file_rows("site parameters for division #{division}", mode: "ADD", rows: rows, iens: { 1 => division })
      require_site(division, taxonomy_ien)
    end

    def site_edit_rows(site, division, taxonomy_ien)
      iens = "#{division},"
      rows = []
      rows << row(SITE_FILE, ".04", iens, "N") unless site[:eiss] == "Y" || site[:eiss] == "N"
      rows << row(SITE_FILE, ".05", iens, taxonomy_ien.to_s) if site[:taxonomy].empty?
      rows
    end

    def require_site(division, taxonomy_ien)
      site = surveyed_site(division)
      raise SetupFailed, "site parameters for division #{division} were not read back" if site.nil?
      unless site[:eiss] == "Y" || site[:eiss] == "N"
        raise SetupFailed, "site parameters for division #{division} did not file the web inclusion field"
      end
      return if site[:taxonomy] == taxonomy_ien.to_s

      raise SetupFailed, "site parameters for division #{division} did not point at taxonomy #{taxonomy_ien}"
    end

    # A prefix read also answers a longer value. The entry used is the one
    # whose indexed value is exactly +value+.
    def exact_entry(file, xref, value, field: ".01")
      RpmsRpc::DdrFileman.list_all(file: file, fields: "@;#{field}", part: value, xref: xref)
        .find { |entry| entry[:pieces].first == value }
    end

    def member_names(taxonomy_ien)
      RpmsRpc::DdrFileman.list_all(file: MEMBER_FILE, fields: "@;.01", iens: ",#{taxonomy_ien},", xref: "#")
        .map { |entry| entry[:pieces].first }
    end

    def read_fields(file, ien, fields)
      got = RpmsRpc::DdrFileman.gets_entry(file: file, iens: "#{Integer(ien)},", fields: fields, flags: "I")
      raise SetupFailed, "could not read file #{file} entry #{ien}" if got.nil? || got[:error] || got[:fields].empty?

      got[:fields]
    end

    def file_rows(what, mode:, rows:, iens: {})
      result = RpmsRpc::DdrFileman.filer(mode: mode, rows: rows, iens: iens)
      raise SetupFailed, "#{what} filer refused: #{describe(result)}" unless result && result[:success]

      result
    end

    def row(file, field, iens, value)
      { file: file, field: field, iens: iens, value: value }
    end

    # FileMan date: (year - 1700) * 10000 + month * 100 + day.
    def fm_date(date)
      ((date.year - 1700) * 10_000) + (date.month * 100) + date.day
    end

    def describe(result)
      return "no reply" if result.nil?

      parts = Array(result[:errors]).map(&:to_s).reject(&:empty?)
      parts += result.values_at(:error, :message, :raw).compact.map(&:to_s).reject(&:empty?)
      parts.empty? ? result.inspect : parts.join(" ")
    end
  end
end
