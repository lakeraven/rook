# frozen_string_literal: true

require "date"
require_relative "crs_twin"

module ParityHarness
  # Files the parity population's communities, a GPRA community taxonomy that
  # holds COMMUNITIES, and the signed-on division's CRS site entry (rook#147,
  # rook#215). OUTSIDE_COMMUNITIES are filed in the community file and are
  # never taxonomy members. Finding one of them already a member is
  # SetupFailed before any write. Every write is a FileMan filing. The reads
  # that decide what to file, including the refusals, all happen before the
  # first write, and each write is read back through the same field comparison.
  # A refused filing or a read that does not show what was filed raises
  # SetupFailed and nothing further is sent.
  class CommunityTaxonomySetup
    class SetupFailed < StandardError; end

    PREFIX = "ZZROOKPARITY "
    COMMUNITIES = [ "ZZROOKPARITY ALPHA", "ZZROOKPARITY BRAVO" ].freeze
    # Filed in #9999999.05 and kept off the GPRA taxonomy. Codes are
    # position-derived and continue after COMMUNITIES with
    # 901 + COMMUNITIES.size + offset. CHARLIE is 903 today (index 9999903).
    # Adding a third taxonomy community gives it 903 and moves CHARLIE to 904,
    # so a twin already holding CHARLIE at 903 / 9999903 is refused by the
    # field check before any write (fail closed), rather than colliding.
    OUTSIDE_COMMUNITIES = [ "ZZROOKPARITY CHARLIE" ].freeze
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
    # County and state come from the single stock UNKNOWN community. A parity
    # community's seven-digit index that another community already holds, a
    # taxonomy of this name that does not point at the community file, more
    # than one exact match for a name this run looks up, a member whose high
    # value is not its low value, an outside community that is a member of
    # the GPRA taxonomy, a member that is not one of the parity communities,
    # the same member twice, a
    # site entry that points at a different taxonomy, and a community whose
    # county, state, code or index is not the one this run would file are all
    # refused here.
    def survey(division)
      county, place_state = unknown_county_and_state
      communities = surveyed_communities
      refuse_taken_indexes(communities)
      taxonomy_ien = surveyed_taxonomy
      members = taxonomy_ien.nil? ? [] : member_names(taxonomy_ien)
      site = surveyed_site(division)
      refuse_other_site_taxonomy(site, taxonomy_ien)
      refuse_community_fields(communities, county, place_state)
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

    # Taxonomy communities are coded 901, 902, ... by position. Outside
    # community codes are 901 + COMMUNITIES.size + offset. Codes are
    # position-derived. Adding a third taxonomy community gives it 903 and
    # moves CHARLIE to 904, so a twin already holding CHARLIE at 903 / 9999903
    # is refused by the field check before any write (fail closed), rather
    # than colliding. The index is "9999" plus that code. County and state
    # are copied later from UNKNOWN. Outside communities are filed and are
    # not taxonomy members.
    def surveyed_communities
      taxonomy = COMMUNITIES.each_with_index.map { |name, offset| community_slot(name, 901 + offset) }
      outside = OUTSIDE_COMMUNITIES.each_with_index.map { |name, offset|
        community_slot(name, 901 + COMMUNITIES.size + offset)
      }
      taxonomy + outside
    end

    def community_slot(name, code_number)
      code = code_number.to_s
      found = exact_entry(COMMUNITY_FILE, "B", name)
      { name: name, code: code, index: "9999#{code}", ien: (Integer(found[:ien]) if found) }
    end

    # The community index is unique. A value the C index already holds for an
    # entry that is not one of these parity communities is refused before any
    # community is filed. A parity community holding the wrong index is named
    # by the field check, not as a stranger's collision.
    def refuse_taken_indexes(communities)
      ours = communities.filter_map { |community| community[:ien]&.to_s }
      communities.each do |community|
        next if community[:ien]

        holder = exact_entry(COMMUNITY_FILE, "C", community[:index], field: ".08")
        next if holder.nil? || ours.include?(holder[:ien].to_s)

        raise SetupFailed, "STCTYCOM index #{community[:index]} (.08) is already held by community #{holder[:ien]}"
      end
    end

    # A taxonomy of this name must point at the community file. Anything else
    # is left as it stands.
    def surveyed_taxonomy
      found = exact_entry(TAXONOMY_FILE, "B", TAXONOMY_NAME)
      return nil unless found

      require_internal("taxonomy #{TAXONOMY_NAME}", file: TAXONOMY_FILE, ien: found[:ien], expected: taxonomy_values)
      Integer(found[:ien])
    end

    # Presence is a full lister read of the site file on the IEN index, with
    # no PART. list_all raises when the list cannot be had, and only an exact
    # IEN match means the division has an entry. gets_entry runs after that,
    # for the fields a later edit might fill. An error or an empty field set
    # is a failed read.
    def surveyed_site(division)
      return nil unless listed_site?(division)

      got = RpmsRpc::DdrFileman.gets_entry(file: SITE_FILE, iens: "#{division},", fields: ".01;.04;.05", flags: "I")
      raise SetupFailed, "site file #{SITE_FILE} read for division #{division} had no reply" if got.nil?
      if got[:error] || got[:fields].to_h.empty?
        raise SetupFailed, "site file #{SITE_FILE} entry for division #{division} could not be read"
      end

      { eiss: got[:fields].dig(".04", :internal).to_s, taxonomy: got[:fields].dig(".05", :internal).to_s }
    end

    # The site file is DINUM on the division, so the entry IEN is the division.
    # PART on the "#" index is an exclusive starting IEN, so the division is
    # matched from the full list.
    def listed_site?(division)
      RpmsRpc::DdrFileman.list_all(file: SITE_FILE, fields: "@;.01", xref: "#")
        .any? { |entry| entry[:ien].to_s == division.to_s }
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

    # A community already on file has to be the one this run would file.
    # Checked after the site pointer, still before any write, so a site that
    # points elsewhere is the refusal that read reports.
    def refuse_community_fields(communities, county, place_state)
      communities.each do |community|
        next unless community[:ien]

        require_internal(
          "community #{community[:name]}",
          file: COMMUNITY_FILE, ien: community[:ien],
          expected: community_values(community, county, place_state)
        )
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
      result = file_rows("community #{community[:name]}", mode: "ADD", rows: rows)
      ien = new_ien(result, "community #{community[:name]}")
      require_internal(
        "community #{community[:name]}",
        file: COMMUNITY_FILE, ien: ien, expected: community_values(community, county, place_state)
      )
      Integer(ien)
    end

    def community_values(community, county, place_state)
      {
        ".01" => community[:name],
        ".02" => county,
        ".03" => place_state,
        ".07" => community[:code],
        ".08" => community[:index]
      }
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
      created_on = fm_date(Date.today).to_s
      rows = [
        row(TAXONOMY_FILE, ".01", iens, TAXONOMY_NAME),
        row(TAXONOMY_FILE, ".02", iens, TAXONOMY_DESCRIPTION),
        row(TAXONOMY_FILE, ".05", iens, duz.to_s),
        row(TAXONOMY_FILE, ".09", iens, created_on),
        row(TAXONOMY_FILE, ".15", iens, COMMUNITY_FILE)
      ]
      result = file_rows("taxonomy #{TAXONOMY_NAME}", mode: "ADD", rows: rows)
      ien = new_ien(result, "taxonomy #{TAXONOMY_NAME}")
      require_internal(
        "taxonomy #{TAXONOMY_NAME}",
        file: TAXONOMY_FILE, ien: ien, expected: filed_taxonomy_values(duz, created_on)
      )
      Integer(ien)
    end

    # An existing taxonomy is identified by its name and the community file.
    # Description, creator and date are whatever the earlier filing stored.
    def taxonomy_values
      { ".01" => TAXONOMY_NAME, ".15" => COMMUNITY_FILE }
    end

    # Read-back after the ADD covers every field this run wrote.
    def filed_taxonomy_values(duz, created_on)
      taxonomy_values.merge(
        ".02" => TAXONOMY_DESCRIPTION,
        ".05" => duz.to_s,
        ".09" => created_on.to_s
      )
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
      result = file_rows("taxonomy members", mode: "ADD", rows: rows)
      parent = ",#{plan[:taxonomy_ien]},"
      missing.each_with_index do |name, offset|
        ien = member_sub_ien(result, offset + 1, parent, name)
        require_internal("taxonomy member #{name}", file: MEMBER_FILE, ien: ien, parent: parent,
                                                     expected: member_values(name))
      end
      missing
    end

    # The filer resolves "+n" to the new sub-IEN: the first piece of the
    # resolved value, which already includes the parent when the reply is a
    # full IENS. With no resolved IEN, the member is the subfile row whose
    # .01 equals +name+ on a lister read with no PART.
    def member_sub_ien(result, placeholder, parent, name)
      resolved = result.fetch(:iens, {}).to_h
      sub = (resolved[placeholder] || resolved[placeholder.to_s]).to_s.split(",").first.to_s
      return sub unless sub.empty?

      found = RpmsRpc::DdrFileman.list_all(file: MEMBER_FILE, fields: "@;.01", iens: parent, xref: "#")
        .find { |entry| entry[:pieces].to_a.first.to_s == name }
      raise SetupFailed, "taxonomy member #{name} could not be read" unless found

      found[:ien].to_s
    end

    def member_values(name)
      { ".01" => name, ".02" => name }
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
      eiss = rows.any? { |filed| filed[:field].to_s == ".04" } ? "N" : site[:eiss]
      require_site_values(division, eiss, plan[:taxonomy_ien])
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
      require_site_values(division, "N", taxonomy_ien, filed_location: true)
    end

    def site_edit_rows(site, division, taxonomy_ien)
      iens = "#{division},"
      rows = []
      rows << row(SITE_FILE, ".04", iens, "N") unless site[:eiss] == "Y" || site[:eiss] == "N"
      rows << row(SITE_FILE, ".05", iens, taxonomy_ien.to_s) if site[:taxonomy].empty?
      rows
    end

    # .04 and .05 are read back after every site write. .01 is read back when
    # this run filed it, which is the DINUM ADD and not an EDIT of a row that
    # is already there.
    def require_site_values(division, eiss, taxonomy_ien, filed_location: false)
      expected = { ".04" => eiss, ".05" => taxonomy_ien.to_s }
      expected[".01"] = division.to_s if filed_location
      require_internal(
        "site parameters for division #{division}",
        file: SITE_FILE, ien: division, expected: expected
      )
    end

    # A prefix read also answers a longer value. The entry used is the single
    # one whose indexed value is exactly +value+. Two exact matches are a
    # refusal: the UNKNOWN community, each parity community and the taxonomy
    # name are all looked up through here.
    def exact_entry(file, xref, value, field: ".01")
      matches = RpmsRpc::DdrFileman.list_all(file: file, fields: "@;#{field}", part: value, xref: xref)
        .select { |entry| entry[:pieces].first == value }
      raise SetupFailed, "duplicate entry for #{value}" if matches.size > 1

      matches.first
    end

    # Every member already stored must have .02 equal to .01, be one of the
    # parity communities, and appear once. Missing communities are filed
    # later. A field mismatch, a foreign member or a duplicate raises here,
    # before any write. The names come back for the "already a member" decision.
    def member_names(taxonomy_ien)
      parent = ",#{taxonomy_ien},"
      rows = RpmsRpc::DdrFileman.list_all(file: MEMBER_FILE, fields: "@;.01;.02", iens: parent, xref: "#")
      names = []
      rows.each do |entry|
        name = entry[:pieces].to_a.first.to_s
        require_internal("taxonomy member #{name}", file: MEMBER_FILE, ien: entry[:ien], parent: parent,
                                                     expected: member_values(name))
        refuse_member_name(name, names)
        names << name
      end
      names
    end

    def refuse_member_name(name, names)
      if OUTSIDE_COMMUNITIES.include?(name)
        raise SetupFailed, "outside community #{name} is a member of the GPRA taxonomy"
      end

      raise SetupFailed, "taxonomy member #{name} is not a parity community" unless COMMUNITIES.include?(name)
      raise SetupFailed, "duplicate taxonomy member #{name}" if names.include?(name)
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

    # GETS ENTRY of one IENS. A member row is stored at "<sub>,<parent>,".
    def read_internal(file, iens, fields)
      RpmsRpc::DdrFileman.gets_entry(file: file, iens: iens, fields: fields.join(";"), flags: "I")
    end

    def new_ien(result, what)
      ien = result.fetch(:iens, {}).to_h[1].to_s.delete_suffix(",")
      raise SetupFailed, "#{what} could not be read" if ien.empty?

      ien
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
