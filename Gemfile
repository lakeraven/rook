# frozen_string_literal: true

source "https://rubygems.org"

gemspec

group :development, :test do
  gem "rake", require: false
  gem "rubocop-rails-omakase", require: false
  gem "minitest", "~> 5.0"
  gem "cucumber", "~> 9.0", require: false
  gem "json_schemer", "~> 2.5", require: false
end

# The CRS parity harness (features/parity, rook#142) reaches the RPMS twin
# through rpms-rpc. It is a harness dependency, never a gem one. The ref is
# the rpms-rpc main commit that added RpmsRpc::Crs (rpms-rpc#920); move to
# the openrpms release tag once rpms-rpc tags a build that has it.
group :parity do
  gem "rpms-rpc", git: "https://github.com/lakeraven/rpms-rpc", ref: "0125cdb0ee00f6cafbc4b51737195b3d442486fc", require: false
end

# The workstation runner's PostgreSQL publisher (ADR 0003, rook#161). It is a
# runner dependency, never a gem one: the CSV publisher needs nothing, and a
# host that only computes measures must not pull a database driver.
group :runner do
  gem "pg", "~> 1.5", require: false
end
