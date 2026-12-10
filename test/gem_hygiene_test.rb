# frozen_string_literal: true

require "test_helper"

# Guards the two most expensive lies (product facts, 2026-09-07):
#
# 1. Rook is a Rails-FREE compute gem — it must never regrow a rails
#    dependency or advertise itself as a Rails engine. A host application
#    (rook-saas) supplies persistence and HTTP; this gem boots with plain
#    Ruby ("gem until it breaks" — reopening this is an ADR, not a drift).
# 2. The demo's GPRA packaging is UDS/eCQM-shaped logic under GPRA labels —
#    it must be impossible to mistake for the CRS-faithful engine
#    (Rook::Crs). The id-level fence: every demo GPRA measure id says so.
class GemHygieneTest < Minitest::Test
  def gemspec
    @gemspec ||= Gem::Specification.load(File.expand_path("../rook.gemspec", __dir__))
  end

  def test_gem_has_no_rails_dependency
    dependency_names = gemspec.dependencies.map(&:name)

    refute_includes dependency_names, "rails"
    refute_includes dependency_names, "railties"
    refute_includes dependency_names, "activerecord"
  end

  def test_gem_does_not_advertise_itself_as_a_rails_engine
    refute_match(/rails engine/i, gemspec.summary.to_s)
    refute_match(/rails engine/i, gemspec.description.to_s)
  end

  def test_packaged_files_are_lib_only
    assert(gemspec.files.none? { |f| f.start_with?("app/", "config/", "db/") },
           "a compute gem packages lib/ only — app/config/db belong to a host")
  end

  def test_demo_gpra_measures_are_fenced_by_id
    Rook::Demo::Report.gpra_measures.each do |measure|
      assert measure.id.start_with?("demo-"),
             "#{measure.id}: demo GPRA measures must carry the demo- id prefix so " \
             "UDS-shaped logic under GPRA labels cannot be mistaken for Rook::Crs " \
             "(crs-v26-* ids)"
    end
  end

  def test_demo_gpra_framework_is_labeled_a_preview
    assert_match(/demo preview/, Rook::Demo::Report.gpra.framework)
  end

  # rook#142: the parity harness seeds the RPMS twin through rpms-rpc, so
  # rpms-rpc is a dependency of the HARNESS — a Gemfile group, pinned to the
  # tag of the openrpms release the twin runs — and never of the rook gem. A
  # host that computes measures from FHIR must not pull a broker client.
  def test_rpms_rpc_is_a_parity_only_dependency
    refute_includes gemspec.dependencies.map(&:name), "rpms-rpc", "rpms-rpc must not be a gem dependency"

    require "bundler"
    gemfile = File.expand_path("../Gemfile", __dir__)
    definition = Bundler::Dsl.evaluate(gemfile, nil, {})
    dependency = definition.dependencies.find { |d| d.name == "rpms-rpc" }

    refute_nil dependency, "the Gemfile must carry rpms-rpc for the parity harness (group :parity)"
    assert_includes dependency.groups, :parity, "rpms-rpc belongs to the :parity group"
    refute_includes dependency.groups, :default, "rpms-rpc must not be a default-group (runtime) dependency"
    assert_kind_of Bundler::Source::Git, dependency.source, "rpms-rpc is taken from its git repository"
    options = dependency.source.options
    assert_nil options["branch"], "a branch is not a pin: rpms-rpc must be pinned to a tag or an exact ref"
    pin = options["tag"] || options["ref"]
    # The destination is the openrpms release tag the twin runs
    # (bcer-<ver>-<date>-<sha>-ydb). Until rpms-rpc tags a build that carries
    # RpmsRpc::Crs (rpms-rpc#920, PR #933), an exact commit ref is accepted.
    assert_match(/\A(bcer-\d+\.\d+-\d{8}-\h{7}-ydb|\h{7,40})\z/, pin.to_s,
      "rpms-rpc must be pinned to the openrpms release tag the twin runs (e.g. bcer-9.0-20261124-60d39b6-ydb) " \
      "or an exact commit, got #{pin.inspect}")
  end

  # rook#141: duplicate continuity run json keys must be rejected via
  # JSON.parse(allow_duplicate_key: false); json 2.13+ is the first release
  # that honors that option.
  def test_gemspec_declares_json_dependency_for_duplicate_key_rejection
    json_dep = gemspec.dependencies.find { |d| d.name == "json" }

    refute_nil json_dep, 'gemspec must declare a runtime dependency on "json"'
    requirement = json_dep.requirement
    refute requirement.satisfied_by?(Gem::Version.new("2.12.0"))
    assert requirement.satisfied_by?(Gem::Version.new("2.13.0"))
    assert requirement.satisfied_by?(Gem::Version.new("3.0.0"))
  end

  def test_requiring_rook_does_not_load_rpms_rpc
    lib = File.expand_path("../lib", __dir__)
    loaded = IO.popen([ RbConfig.ruby, "-I#{lib}", "-e", 'require "rook"; puts(defined?(RpmsRpc) ? "loaded" : "absent")' ], &:read).strip

    assert_equal "absent", loaded, "require \"rook\" must not load rpms-rpc; only the parity harness does"
  end
end
