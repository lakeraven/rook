# frozen_string_literal: true

source "https://rubygems.org"

gemspec

group :development, :test do
  gem "rake", require: false
  gem "rubocop-rails-omakase", require: false
  gem "minitest", "~> 5.0"
  gem "cucumber", "~> 9.0", require: false
end

# The CRS parity harness (features/parity, rook#142) reaches the RPMS twin
# through rpms-rpc. It is a harness dependency, never a gem one. The ref is
# the commit that carries RpmsRpc::Crs (rpms-rpc#920, PR #933); move to the
# openrpms release tag once rpms-rpc tags a build that has it.
group :parity do
  gem "rpms-rpc", git: "https://github.com/lakeraven/rpms-rpc", ref: "40a93b25f2a523f307359affedd4fd42b218a386", require: false
end
