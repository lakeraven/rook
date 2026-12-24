# frozen_string_literal: true

require "yaml"

module Rook
  module Runner
    # One site's runner configuration (#164). It lives outside the repo, on the
    # workstation, and holds no secrets: only folders, layout names and the
    # counting rules the site chose.
    class SiteConfig
      class ConfigError < StandardError; end

      Source = Data.define(:role, :folder, :layout)

      ROLES = %w[encounters appointments published_provider_week published_clinic_week].freeze
      REQUIRED_ROLES = %w[encounters appointments].freeze
      TOP_KEYS = %w[site sources publish publish_folder rules].freeze
      SOURCE_KEYS = %w[folder layout].freeze
      PUBLISH_KEYS = {
        "csv" => %w[kind folder],
        "postgres" => %w[kind host port dbname user schema read_role]
      }.freeze
      RULE_DEFAULTS = {
        "completed_status" => "Completed",
        "no_show_status" => "No Show",
        "match_providers_by" => "id",
        "small_count" => 11,
        "rvu_tolerance" => 0.01
      }.freeze

      attr_reader :path, :site, :sources, :publish, :rules

      def self.load(path)
        raise ConfigError, "config file not found: #{path}" unless File.file?(path)

        data = YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [], aliases: false)
        new(data, path: path)
      rescue Psych::Exception => e
        raise ConfigError, "config file is not valid YAML (#{e.class.name.split('::').last})"
      end

      def initialize(data, path:)
        raise ConfigError, "config must be a mapping" unless data.is_a?(Hash)

        unknown = data.keys - TOP_KEYS
        raise ConfigError, "unknown settings: #{unknown.join(', ')}" unless unknown.empty?

        @path = path
        @base = File.dirname(File.expand_path(path))
        @site = data["site"].to_s.strip
        raise ConfigError, "site: give the site a name" if @site.empty?

        @sources = build_sources(data["sources"])
        @publish = build_publish(data)

        @rules = build_rules(data["rules"] || {})
        freeze
      end

      def source(role) = @sources[role]

      # The publisher this site chose: a CSV folder (the default) or a
      # PostgreSQL schema.
      def publisher
        options = @publish.reject { |k, _| k == "kind" }.transform_keys(&:to_sym)
        case @publish["kind"]
        when "csv" then CsvPublisher.new(**options)
        when "postgres" then PostgresPublisher.new(**options)
        end
      end

      private

      def resolve(folder) = File.expand_path(folder, @base)

      def build_sources(list)
        raise ConfigError, "sources: list at least the encounters and appointments folders" unless list.is_a?(Hash)

        unknown = list.keys - ROLES
        raise ConfigError, "sources: unknown source #{unknown.first}" unless unknown.empty?

        missing = REQUIRED_ROLES - list.keys
        raise ConfigError, "sources: #{missing.first} is required" unless missing.empty?

        shipped = ExtractLayout.shipped
        list.to_h do |role, entry|
          raise ConfigError, "sources.#{role}: give a folder and a layout" unless entry.is_a?(Hash)

          unknown_keys = entry.keys - SOURCE_KEYS
          raise ConfigError, "sources.#{role}: unknown setting #{unknown_keys.first}" unless unknown_keys.empty?
          raise ConfigError, "sources.#{role}.folder: name the folder" if entry["folder"].to_s.strip.empty?

          folder = resolve(entry["folder"].to_s)
          raise ConfigError, "sources.#{role}.folder: folder not found" unless File.directory?(folder)

          layout_name = entry["layout"].to_s
          layout = shipped[layout_name]
          raise ConfigError, "sources.#{role}.layout: unknown layout #{layout_name.inspect}" unless layout

          [ role, Source.new(role: role, folder: folder, layout: layout) ]
        end.freeze
      end

      # publish: { kind: csv, folder: ... } or { kind: postgres, dbname: ..., ... }.
      # publish_folder: is shorthand for a CSV folder.
      def build_publish(data)
        if data.key?("publish") && data.key?("publish_folder")
          raise ConfigError, "use publish or publish_folder, not both"
        end

        given = data.key?("publish") ? data["publish"] : { "kind" => "csv", "folder" => data["publish_folder"] }
        raise ConfigError, "publish: say where the tables go (kind csv or postgres)" unless given.is_a?(Hash)

        kind = given["kind"].to_s
        allowed = PUBLISH_KEYS[kind]
        raise ConfigError, "publish.kind must be csv or postgres" unless allowed

        if given.key?("password")
          raise ConfigError, "publish.password: never put a password in the config; use PGPASSWORD or a pgpass file"
        end

        unknown = given.keys - allowed
        raise ConfigError, "publish: unknown setting #{unknown.first}" unless unknown.empty?

        case kind
        when "csv"
          folder = given["folder"].to_s
          raise ConfigError, "publish.folder: set the folder the BI tool reads" if folder.strip.empty?

          { "kind" => "csv", "folder" => resolve(folder) }.freeze
        when "postgres"
          dbname = given["dbname"].to_s
          raise ConfigError, "publish.dbname: name the database" if dbname.strip.empty?

          schema = (given["schema"] || "rook_reporting").to_s
          port = given["port"]
          raise ConfigError, "publish.port must be a whole number" unless port.nil? || port.is_a?(Integer)

          { "kind" => "postgres", "host" => (given["host"] || "localhost").to_s, "port" => port,
            "dbname" => dbname, "user" => given["user"]&.to_s, "schema" => schema,
            "read_role" => given["read_role"]&.to_s }.freeze
        end
      end

      def build_rules(given)
        raise ConfigError, "rules must be a mapping" unless given.is_a?(Hash)

        unknown = given.keys - RULE_DEFAULTS.keys
        raise ConfigError, "rules: unknown rule #{unknown.first}" unless unknown.empty?

        rules = RULE_DEFAULTS.merge(given)
        unless %w[id name].include?(rules["match_providers_by"].to_s)
          raise ConfigError, "rules.match_providers_by must be id or name"
        end
        raise ConfigError, "rules.small_count must be a whole number" unless rules["small_count"].is_a?(Integer)
        unless rules["rvu_tolerance"].is_a?(Numeric) && !rules["rvu_tolerance"].negative?
          raise ConfigError, "rules.rvu_tolerance must be a number, 0 or more"
        end

        rules.transform_values { |v| v.is_a?(String) ? v.freeze : v }.freeze
      end
    end
  end
end
