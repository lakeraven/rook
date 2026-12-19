# frozen_string_literal: true

require "yaml"
require "rook/crs/terminology"
require "rook/site_profile/application"
require "rook/site_profile/validation"
require "rook/site_profile/beneficiary"

module Rook
  # A versioned YAML map from a non-RPMS site's own codes to the IHS clinic
  # code and v3-ActCode class the CRS contract reads. Applied at the ingest
  # seam (rook#138). Measure logic never sees the site's code system.
  #
  # +load+ confirms the path is a regular file and checks +File.size+ before
  # +File.binread+. A directory, device, or other non-regular file is
  # +InvalidProfileError+. A file larger than 1 MiB is rejected before the
  # read. Bytes are forced to UTF-8, and invalid UTF-8 is rejected regardless
  # of +Encoding.default_external+. +TypeError+ and +ArgumentError+ from that
  # read become +InvalidProfileError+. +Psych.parse_stream+ then rejects a
  # second document, any duplicate key, a merge key +<<+ (plain, quoted, or
  # literal — Psych merges every untagged +<<+ key), and any explicit YAML
  # tag. +YAML.safe_load+ loads the text (no permitted classes, aliases off).
  # +SystemStackError+, +ArgumentError+, and +TypeError+ from that build
  # become +InvalidProfileError+. +load+ rescues +SystemCallError+ (the
  # +Errno+ family), +Psych::Exception+, +EncodingError+, and
  # +InvalidProfileError+ raised while building into +InvalidProfileError+
  # naming the file basename. +version+, entry codes, and the system URI
  # reject leading or trailing whitespace; the system URI rejects whitespace
  # anywhere, and +version+ and entry codes reject +\p{C}+, +\p{Zl}+, +\p{Zp}+, default-ignorable code points and blank fillers (U+115F, U+1160,
  # U+3164, U+FFA0, U+2800). A lone Hash +extension+ on an Encounter is read as a one-element list. Tokens are dup'd
  # and frozen. The caller's objects are not frozen and are not aliased.
  #
  # +apply+ requires an Array and deep-copies it. An encounter with exactly
  # one readable site code in the profile system, mapped to a category that
  # has a v3-ActCode, gets that IHS clinic concept prepended at +type[0]+ and
  # that class. A profile-system code or location value that is absent or not
  # a String is +unreadable site code+ and stays undetermined even when a
  # sibling code is present. In-hospital has no v3-ActCode and stays
  # undetermined — it is absent from +CLASS_BY_CATEGORY+ so it cannot
  # collapse into IMP. Every other encounter loses any IHS clinic coding and
  # +class+ and is counted on +Application#undetermined+. Determining an
  # encounter drops a prior undetermined extension; leaving one undetermined
  # replaces that extension instead of stacking it.
  #
  # An optional +beneficiary+ section (rook#174, see +Beneficiary+) lists
  # ordered rules, each a +registration_field+ (a Patient extension by +url+,
  # its value mapped through +values+) or a +roster+ (inline Patient id
  # entries), that establish a two-digit IHS beneficiary classification.
  # +apply+ then writes the canonical beneficiary fact with the rule, source,
  # and version that set it, or fails closed: no canonical fact and a "could
  # not determine" extension, counted on +Application#beneficiary_undetermined+.
  # Without the section, Patients are left untouched.
  class SiteProfile
    include Validation

    class InvalidProfileError < StandardError; end

    SOURCES = %w[department location encounter_type].freeze
    SERVICE_CATEGORIES = [
      "ambulatory",
      "day surgery",
      "observation",
      "hospitalization",
      "in-hospital",
      "telemedicine"
    ].freeze
    # v3-ActCode for each category that has one. In-hospital is a valid
    # profile category and is intentionally missing here.
    CLASS_BY_CATEGORY = {
      "ambulatory" => "AMB",
      "day surgery" => "SS",
      "observation" => "OBSENC",
      "hospitalization" => "IMP",
      "telemedicine" => "VR"
    }.freeze

    ACT_CODE_SYSTEM = "http://terminology.hl7.org/CodeSystem/v3-ActCode"
    PROVENANCE_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/site-profile-version"
    UNDETERMINED_EXTENSION = "https://terminology.lakeraven.com/StructureDefinition/site-profile-undetermined"

    REASON_NO_SITE_CODE = "no site code"
    REASON_MULTIPLE_SITE_CODES = "multiple site codes"
    REASON_UNMAPPED = "unmapped"
    REASON_NO_CANONICAL_SERVICE_CATEGORY = "no canonical service category"
    REASON_UNREADABLE_SITE_CODE = "unreadable site code"

    # Larger files are rejected before they are read.
    MAX_PROFILE_BYTES = 1024 * 1024

    TOP_LEVEL_KEYS = %w[version clinic_map beneficiary].freeze
    CLINIC_MAP_KEYS = %w[source system entries].freeze
    ENTRY_KEYS = %w[code ihs_clinic service_category].freeze
    CODE_URI_PREFIXES = %w[http:// https:// urn:].freeze
    EDGE_WHITESPACE = /\A[[:space:]]|[[:space:]]\z/
    # Unicode Other (control, format, surrogate, private use, unassigned) and
    # the line and paragraph separators (Zl, Zp).
    # Also default-ignorable code points and the blank fillers that render as nothing.
    OTHER_CHAR = /[\p{C}\p{Zl}\p{Zp}\p{Default_Ignorable_Code_Point}\u115F\u1160\u3164\uFFA0\u2800]/
    IHS_CLINIC_CODE = /\A[0-9A-Z]{2}\z/

    # Sentinel mixed into collected codes. A String site code never collides
    # with it. Presence fails the encounter closed, siblings included.
    UNREADABLE_CODE = :unreadable_site_code
    Entry = Data.define(:code, :ihs_clinic, :service_category)
    private_constant :Entry, :UNREADABLE_CODE

    attr_reader :version, :source, :system

    def self.load(path)
      basename = profile_basename(path)
      text = read_profile_text(path, basename)
      validate_profile_text!(text, basename)
      build_profile(text, basename)
    rescue SystemCallError, Psych::Exception, EncodingError => error
      raise InvalidProfileError, "#{basename}: #{error.message}"
    end

    def self.profile_basename(path)
      string = path.to_s
      return "profile" if string.include?("\0")

      File.basename(string)
    end

    # Non-regular files and files over 1 MiB are refused before the read.
    # +TypeError+ and +ArgumentError+ here are a nil path, a non-path, or a
    # NUL byte. +build_profile+ rescues those classes again so +safe_load+
    # cannot leak them.
    def self.read_profile_text(path, basename)
      reject_non_regular_profile!(path, basename)
      if File.size(path) > MAX_PROFILE_BYTES
        raise InvalidProfileError, "#{basename}: profile is larger than 1 MiB"
      end

      File.binread(path).force_encoding(Encoding::UTF_8)
    rescue TypeError, ArgumentError => error
      raise InvalidProfileError, "#{basename}: #{error.message}"
    end

    # +File.stat+ raises +Errno::ENOENT+ for a missing path, which +load+
    # wraps. A path that exists and is not a regular file is refused here,
    # before +File.size+ or +File.binread+.
    def self.reject_non_regular_profile!(path, basename)
      return if File.stat(path).file?

      raise InvalidProfileError, "#{basename}: profile must be a regular file"
    end

    def self.validate_profile_text!(text, basename)
      if text.bytesize > MAX_PROFILE_BYTES
        raise InvalidProfileError, "#{basename}: profile is larger than 1 MiB"
      end
      return if text.valid_encoding?

      raise InvalidProfileError, "#{basename}: invalid encoding"
    end

    def self.build_profile(text, basename)
      reject_profile_yaml!(text)
      new(YAML.safe_load(text, permitted_classes: [], aliases: false))
    rescue InvalidProfileError => error
      raise InvalidProfileError, "#{basename}: #{error.message}"
    rescue SystemStackError, ArgumentError, TypeError => error
      raise InvalidProfileError, "#{basename}: #{error.message}"
    end

    # Walk the node tree before safe_load. Psych keeps the last duplicate
    # key and the first document; both are rejected here. A merge key and
    # any explicit tag are rejected here too.
    def self.reject_profile_yaml!(text)
      documents = Psych.parse_stream(text).children.grep(Psych::Nodes::Document)
      raise InvalidProfileError, "more than one document" if documents.size > 1

      pending = documents.dup
      until pending.empty?
        node = pending.pop
        reject_yaml_tag!(node)
        case node
        when Psych::Nodes::Mapping
          reject_duplicate_mapping_keys!(node)
          pending.concat(node.children) if node.children
        when Psych::Nodes::Document, Psych::Nodes::Sequence
          pending.concat(node.children) if node.children
        end
      end
    end

    def self.reject_yaml_tag!(node)
      return if node.tag.nil? || node.tag.empty?

      raise InvalidProfileError, "tags are not allowed"
    end

    def self.reject_duplicate_mapping_keys!(mapping)
      seen = {}
      Array(mapping.children).each_slice(2) do |key_node, _value|
        reject_yaml_tag!(key_node)
        reject_merge_key!(key_node)
        name = yaml_key_name(key_node)
        raise InvalidProfileError, "duplicate key #{name.inspect}" if seen[name]

        seen[name] = true
      end
    end

    # Psych merges a key whose scalar value is "<<" unless that node is
    # explicitly tagged as a string (tag:yaml.org,2002:str). A plain <<,
    # a quoted "<<" or '<<', and a literal << all merge, because their
    # tag stays nil, and the merged map overrides earlier keys. Explicit
    # tags are refused before this runs.
    def self.reject_merge_key!(node)
      return unless node.is_a?(Psych::Nodes::Scalar)
      return unless node.value == "<<"

      raise InvalidProfileError, "merge key << is not allowed"
    end

    def self.yaml_key_name(node)
      case node
      when Psych::Nodes::Scalar
        node.value
      when Psych::Nodes::Alias
        node.anchor.to_s
      else
        node.class.name.split("::").last
      end
    end
    private_class_method :profile_basename, :read_profile_text, :reject_non_regular_profile!,
                         :validate_profile_text!, :build_profile, :reject_profile_yaml!,
                         :reject_yaml_tag!, :reject_duplicate_mapping_keys!, :reject_merge_key!,
                         :yaml_key_name

    def initialize(data)
      raise InvalidProfileError, "profile must be a mapping" unless data.is_a?(Hash)

      require_known_keys(data, TOP_LEVEL_KEYS, "profile")
      @version = freeze_token(data["version"], "version", invisible: true)
      clinic_map = require_clinic_map(data["clinic_map"])
      require_known_keys(clinic_map, CLINIC_MAP_KEYS, "clinic_map")
      @source = require_source(clinic_map["source"])
      @system = require_system(clinic_map["system"])
      @by_code = parse_entries(clinic_map["entries"])
      @beneficiary = Beneficiary.new(data["beneficiary"], @version) if data.key?("beneficiary")
    end

    def apply(resources)
      raise ArgumentError, "resources must be an Array" unless resources.is_a?(Array)

      counts = Hash.new(0)
      beneficiary_counts = Hash.new(0)
      applied = resources.map do |resource|
        copy = deep_copy(resource)
        mark = apply_resource(copy)
        counts[mark] += 1 if mark
        reason = apply_beneficiary(copy)
        beneficiary_counts[reason] += 1 if reason
        copy
      end

      Application.new(
        version: @version,
        resources: applied,
        undetermined: undetermined_list(counts),
        beneficiary_undetermined: beneficiary_undetermined_list(beneficiary_counts)
      )
    end

    private

    def require_clinic_map(value)
      unless value.is_a?(Hash)
        raise InvalidProfileError, "clinic_map must be a mapping"
      end

      value
    end

    def require_source(value)
      unless SOURCES.include?(value)
        raise InvalidProfileError, "source #{value.inspect} is not a site code source"
      end

      value.dup.freeze
    end

    # +http://+, +https://+, or +urn:+, then at least one character, with no
    # whitespace and no +\p{C}+ anywhere in the value.
    def require_system(value)
      unless absolute_uri?(value)
        raise InvalidProfileError, "system must be an absolute http, https, or urn URI"
      end

      value.dup.freeze
    end

    def parse_entries(raw)
      unless raw.is_a?(Array) && !raw.empty?
        raise InvalidProfileError, "entries must be a non-empty list"
      end

      seen = {}
      raw.each do |entry|
        parsed = parse_entry(entry)
        if seen.key?(parsed.code)
          raise InvalidProfileError, "duplicate code #{parsed.code}"
        end

        seen[parsed.code] = parsed
      end
      seen.freeze
    end

    def parse_entry(entry)
      unless entry.is_a?(Hash)
        raise InvalidProfileError, "entry must be a mapping"
      end

      require_known_keys(entry, ENTRY_KEYS, "entry")
      Entry.new(
        code: freeze_token(entry["code"], "code", invisible: true),
        ihs_clinic: require_ihs_clinic(entry["ihs_clinic"]),
        service_category: require_service_category(entry["service_category"])
      )
    end

    def require_ihs_clinic(value)
      unless value.is_a?(String) && value.match?(IHS_CLINIC_CODE)
        raise InvalidProfileError, "ihs_clinic must match [0-9A-Z]{2}"
      end

      value.dup.freeze
    end

    def require_service_category(value)
      unless SERVICE_CATEGORIES.include?(value)
        raise InvalidProfileError, "service_category #{value.inspect} is not a service category"
      end

      value.dup.freeze
    end

    def apply_resource(resource)
      return unless encounter?(resource)

      codes = distinct_site_codes(resource)
      entry, class_code = mapped_class(codes)
      if class_code
        write_determined(resource, entry, class_code)
        nil
      else
        reason, code = undetermined_mark(codes, entry)
        write_undetermined(resource, reason)
        [ reason, code ]
      end
    end

    # Patients only, and only when the profile has a beneficiary section.
    def apply_beneficiary(resource)
      return unless @beneficiary
      return unless resource.is_a?(Hash) && resource["resourceType"] == "Patient"

      @beneficiary.apply(resource)
    end

    def encounter?(resource)
      resource.is_a?(Hash) && resource["resourceType"] == "Encounter"
    end

    # Exactly one mapped code whose category has a v3-ActCode. A missing
    # class (in-hospital, or any category not in the table) is not filled in.
    # An unreadable code is never mapped, even when a sibling would be.
    def mapped_class(codes)
      return [ nil, nil ] if unreadable_codes?(codes)
      return [ nil, nil ] unless codes.size == 1

      entry = @by_code[codes.first]
      return [ nil, nil ] unless entry

      [ entry, CLASS_BY_CATEGORY[entry.service_category] ]
    end

    def undetermined_mark(codes, entry)
      if unreadable_codes?(codes)
        [ REASON_UNREADABLE_SITE_CODE, nil ]
      elsif codes.empty?
        [ REASON_NO_SITE_CODE, nil ]
      elsif codes.size > 1
        [ REASON_MULTIPLE_SITE_CODES, nil ]
      elsif entry.nil?
        [ REASON_UNMAPPED, codes.first ]
      else
        [ REASON_NO_CANONICAL_SERVICE_CATEGORY, codes.first ]
      end
    end

    def unreadable_codes?(codes)
      codes.any?(UNREADABLE_CODE)
    end

    def distinct_site_codes(encounter)
      codes = site_codes(encounter)
      return codes if unreadable_codes?(codes)

      codes.uniq
    end

    def site_codes(encounter)
      case @source
      when "department"
        department_codes(encounter)
      when "encounter_type"
        encounter_type_codes(encounter)
      when "location"
        location_codes(encounter)
      end
    end

    def department_codes(encounter)
      service_type = encounter["serviceType"]
      return [] unless service_type.is_a?(Hash)

      codes_in_coding_array(service_type["coding"])
    end

    def encounter_type_codes(encounter)
      concepts = encounter["type"]
      return [] unless concepts.is_a?(Array)

      concepts.flat_map { |concept| codes_on_concept(concept) }
    end

    def codes_on_concept(concept)
      return [] unless concept.is_a?(Hash)

      codes_in_coding_array(concept["coding"])
    end

    def location_codes(encounter)
      locations = encounter["location"]
      return [] unless locations.is_a?(Array)

      locations.filter_map { |entry| location_code(entry) }
    end

    def location_code(entry)
      return unless entry.is_a?(Hash)

      location = entry["location"]
      return unless location.is_a?(Hash)

      identifier = location["identifier"]
      return unless identifier.is_a?(Hash)
      return unless identifier["system"] == @system

      value = identifier["value"]
      return UNREADABLE_CODE unless value.is_a?(String)

      value
    end

    def codes_in_coding_array(coding)
      return [] unless coding.is_a?(Array)

      coding.filter_map { |entry| coding_code(entry) }
    end

    def coding_code(entry)
      return unless entry.is_a?(Hash)
      return unless entry["system"] == @system

      value = entry["code"]
      # A string counts, including a blank. Absent or non-string fails closed
      # so a sibling code cannot determine the encounter.
      return UNREADABLE_CODE unless value.is_a?(String)

      value
    end

    def write_determined(encounter, entry, class_code)
      strip_ihs_clinic!(encounter)
      strip_undetermined!(encounter)
      type = encounter["type"]
      # A malformed type cannot carry a coding. Start a fresh list.
      type = [] unless type.is_a?(Array)
      type.unshift({ "coding" => [ clinic_coding(entry.ihs_clinic) ] })
      encounter["type"] = type
      encounter["class"] = act_class(class_code)
    end

    def write_undetermined(encounter, reason)
      strip_ihs_clinic!(encounter)
      encounter.delete("class")
      extensions = extension_list(encounter["extension"]) || []
      kept = extensions.reject { |entry| undetermined_extension?(entry) }
      kept << { "url" => UNDETERMINED_EXTENSION, "valueString" => reason }
      encounter["extension"] = kept
    end

    def strip_undetermined!(encounter)
      extensions = extension_list(encounter["extension"])
      return unless extensions

      kept = extensions.reject { |entry| undetermined_extension?(entry) }
      return if kept.size == extensions.size

      if kept.empty?
        encounter.delete("extension")
      else
        encounter["extension"] = kept
      end
    end

    def undetermined_extension?(entry)
      entry.is_a?(Hash) && entry["url"] == UNDETERMINED_EXTENSION
    end

    # Drop only Hash codings whose system is the IHS clinic system. Anything
    # else (a non-array +type+, a non-hash concept, a non-array +coding+, a
    # non-hash coding) stays, so a malformed shape does not raise.
    def strip_ihs_clinic!(encounter)
      type = encounter["type"]
      return unless type.is_a?(Array)

      encounter["type"] = type.flat_map { |concept| without_ihs_clinic(concept) }
    end

    def without_ihs_clinic(concept)
      return [ concept ] unless concept.is_a?(Hash)

      coding = concept["coding"]
      return [ concept ] unless coding.is_a?(Array)

      kept = coding.reject { |entry| ihs_clinic_coding?(entry) }
      return [ concept ] if kept.size == coding.size
      return [] if kept.empty?

      [ concept.merge("coding" => kept) ]
    end

    def ihs_clinic_coding?(entry)
      entry.is_a?(Hash) && entry["system"] == Rook::Crs::Terminology::CLINIC_CODE_SYSTEM
    end

    def clinic_coding(ihs_clinic)
      {
        "system" => Rook::Crs::Terminology::CLINIC_CODE_SYSTEM,
        "code" => ihs_clinic,
        "extension" => [ provenance ]
      }
    end

    def act_class(class_code)
      {
        "system" => ACT_CODE_SYSTEM,
        "code" => class_code,
        "extension" => [ provenance ]
      }
    end

    def provenance
      { "url" => PROVENANCE_EXTENSION, "valueString" => @version }
    end

    def undetermined_list(counts)
      rows = counts.map do |(reason, code), count|
        Undetermined.new(code: code&.dup&.freeze, reason: reason, count: count)
      end
      rows.sort_by { |row| [ row.reason, row.code.nil? ? 0 : 1, row.code.to_s ] }.freeze
    end

    def beneficiary_undetermined_list(counts)
      counts.map { |reason, count| BeneficiaryUndetermined.new(reason: reason, count: count) }
            .sort_by(&:reason).freeze
    end

    def deep_copy(object)
      case object
      when Hash
        copy = {}
        object.each { |key, value| copy[deep_copy(key)] = deep_copy(value) }
        copy
      when Array
        object.map { |value| deep_copy(value) }
      when String
        object.dup
      else
        object
      end
    end
  end
end
