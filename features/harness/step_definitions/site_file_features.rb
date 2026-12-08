# frozen_string_literal: true

# Derives harness feature order for site_file_order.feature (rook#200).

module HarnessSiteFileFeatures
  ORDER_FEATURE = "site_file_order.feature"
  COMMUNITY_TAXONOMY = "community_taxonomy.feature"
  SITE_FILE_TAG = "@site_file"

  module_function

  def site_file_features(repo_root = default_repo_root)
    harness = File.join(repo_root, "features/harness")
    Dir[File.join(harness, "*.feature")].sort.filter_map do |path|
      basename = File.basename(path)
      next if basename == ORDER_FEATURE
      next unless feature_carries_site_file_tag?(path)

      File.join("features/harness", basename)
    end
  end

  def community_first_features(repo_root = default_repo_root)
    ordered(site_file_features(repo_root), community_first: true)
  end

  def crs_first_features(repo_root = default_repo_root)
    ordered(site_file_features(repo_root), community_first: false)
  end

  def default_repo_root
    File.expand_path("../../..", __dir__)
  end

  def feature_carries_site_file_tag?(path)
    File.foreach(path, encoding: "UTF-8").any? do |line|
      active = line.sub(/#.*$/, "").strip
      next false if active.empty?
      next false unless active.start_with?("@")

      active.split.any? { |token| token.delete_suffix(":") == SITE_FILE_TAG }
    end
  end
  private_class_method :feature_carries_site_file_tag?

  def ordered(features, community_first:)
    community = features.find { |rel| File.basename(rel) == COMMUNITY_TAXONOMY }
    raise "missing #{COMMUNITY_TAXONOMY} among site-file harness features: #{features.inspect}" if community.nil?

    rest = features.reject { |rel| File.basename(rel) == COMMUNITY_TAXONOMY }
    raise "no site-file harness features besides #{COMMUNITY_TAXONOMY}" if rest.empty?

    community_first ? [ community ] + rest : rest + [ community ]
  end
  private_class_method :ordered
end
