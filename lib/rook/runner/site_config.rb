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
      TOP_KEYS = %w[site sources publish_folder rules].freeze
      RULE_DEFAULTS = {
        "completed_status" => "Completed",
        "no_show_status" => "No Show",
        "match_providers_by" => "id",
        "small_count" => 11,
        "rvu_tolerance" => 0.01
      }.freeze

      attr_reader :path, :site, :sources, :publish_folder, :rules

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
        @publish_folder = resolve(data["publish_folder"].to_s)
        raise ConfigError, "publish_folder: set the folder the BI tool reads" if data["publish_folder"].to_s.strip.empty?

        @rules = build_rules(data["rules"] || {})
        freeze
      end

      def source(role) = @sources[role]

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

          folder = resolve(entry["folder"].to_s)
          raise ConfigError, "sources.#{role}.folder: folder not found" unless File.directory?(folder)

          layout_name = entry["layout"].to_s
          layout = shipped[layout_name]
          raise ConfigError, "sources.#{role}.layout: unknown layout #{layout_name.inspect}" unless layout

          [ role, Source.new(role: role, folder: folder, layout: layout) ]
        end.freeze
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

        rules.transform_values { |v| v.is_a?(String) ? v.freeze : v }.freeze
      end
    end
  end
end
