# frozen_string_literal: true

# Post-boot check that every loaded gem is rook, a default gem, or a declared runtime dep (rook#152).
module ReleasePackagingBoot
  BOOT_SUPPORT_FILE = File.expand_path("release_packaging_boot.rb", __dir__).freeze

  module_function

  def default_gem_names
    Gem::Specification.default_stubs.map(&:name)
  end

  def runtime_dependency_closure(spec, loaded_specs)
    seen = {}
    walk_runtime_deps(spec, loaded_specs, seen)
    seen
  end

  def walk_runtime_deps(spec, loaded_specs, seen)
    return seen unless spec
    return seen if seen.key?(spec.name)

    seen[spec.name] = spec
    spec.runtime_dependencies.each do |dep|
      dep_spec = loaded_specs[dep.name]
      walk_runtime_deps(dep_spec, loaded_specs, seen) if dep_spec
    end
    seen
  end

  def allowed_loaded_spec?(name, allowed, default_names)
    name == "rook" || allowed.key?(name) || default_names.include?(name)
  end

  def undeclared_loaded_specs(loaded_specs, default_names: default_gem_names)
    rook_spec = loaded_specs["rook"]
    return { "rook" => nil } unless rook_spec

    allowed = runtime_dependency_closure(rook_spec, loaded_specs)
    loaded_specs.reject do |name, _spec|
      allowed_loaded_spec?(name, allowed, default_names)
    end
  end

  def path_under_prefix?(path, prefix)
    return false if path.nil? || prefix.nil?
    return false if path.to_s.empty? || prefix.to_s.empty?

    resolved_path = File.realpath(path)
    resolved_prefix = File.realpath(prefix)
    resolved_path == resolved_prefix ||
      resolved_path.start_with?("#{resolved_prefix}#{File::SEPARATOR}")
  rescue SystemCallError
    false
  end

  def boot_check_ruby
    <<~RUBY
      require "rook"
      require #{BOOT_SUPPORT_FILE.inspect}

      offenders = ReleasePackagingBoot.undeclared_loaded_specs(Gem.loaded_specs)
      unless offenders.empty?
        abort("loaded gems not declared as rook runtime dependencies: \#{offenders.keys.sort.join(", ")}")
      end

      rook_spec = Gem.loaded_specs["rook"]
      abort("rook gem spec missing") unless rook_spec
      rook_rb = $LOADED_FEATURES.find { |path| path.end_with?("/rook.rb") }
      puts Rook::VERSION
      puts rook_spec.full_gem_path
      puts rook_rb
      abort("Rook::Crs not defined") unless defined?(Rook::Crs)
    RUBY
  end
end
