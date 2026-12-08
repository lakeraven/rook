# frozen_string_literal: true

# Stubs RpmsRpc::Taxonomy.members from the RPC double's FileMan table
# (taxonomy #9002226 by .01 name, members in #9002226.02101, file .15).

module ParityHarness
  module RpcDoubles
    module_function

    def default_taxonomy_members(fm)
      lambda do |name|
        entries = fm.fetch("9002226", {})
        tax_ien, fields = entries.find { |_ien, row| row[".01"] == name }
        if tax_ien.nil?
          require "rpms_rpc/api/taxonomy"
          raise RpmsRpc::Taxonomy::NotFoundError, "no taxonomy is named #{name.inspect}"
        end

        file = fields[".15"]
        member_rows = fm.fetch("9002226.02101", {}).select { |iens, _| iens.end_with?(",#{tax_ien},") }
        members = member_rows.map do |_iens, row|
          { low: row[".01"], high: row[".02"].to_s, code_system: nil }
        end
        { name: name, kind: :code, file: file, members: members }
      end
    end

    def with_taxonomy_members_stub(fm)
      ParityHarness::RpcDoubles.rpms_rpc!
      require "rpms_rpc/api/taxonomy"
      RpmsRpc::Taxonomy.stub(:members, ParityHarness::RpcDoubles.default_taxonomy_members(fm)) do
        yield if block_given?
      end
    end
  end
end
