# frozen_string_literal: true

require "test_helper"
require_relative "support/rpc_fake_twin"

# Pins LIST^DIC "#" xref +part+ behaviour on the rpc fake twin: exclusive
# lower bound on IEN, not equality (rook#147 spec seat).
class RpcFakeTwinTest < Minitest::Test
  include ParityHarness::RpcDoubles

  def list(fm, file, part:, xref: "#", iens: nil, fields: "@;.01")
    ParityHarness::RpcDoubles.entries(fm, file, fields, part, xref, iens: iens).map { |e| e[:ien].to_s }
  end

  def test_hash_xref_with_part_returns_only_entries_whose_ien_is_greater_than_part
    fm = {
      "9999999.05" => {
        "22224" => { ".01" => "SYNTHETIC COMMUNITY A" },
        "22225" => { ".01" => "SYNTHETIC COMMUNITY B" }
      }
    }
    assert_equal [ "22225" ], list(fm, "9999999.05", part: "22224")
    assert_equal [ "22224", "22225" ], list(fm, "9999999.05", part: "22223")
  end

  def test_hash_xref_with_part_matching_the_only_entry_returns_empty
    fm = { "90241.02" => { "7819" => { ".01" => "7819" } } }
    assert_equal [], list(fm, "90241.02", part: "7819")
  end

  def test_hash_xref_with_part_matching_the_last_entry_returns_empty
    fm = { "9002226" => { "3470" => { ".01" => "OLDER" }, "3472" => { ".01" => "LAST TAXONOMY" } } }
    assert_equal [], list(fm, "9002226", part: "3472")
    assert_equal [ "3472" ], list(fm, "9002226", part: "3470")
  end

  def test_hash_xref_without_part_returns_all_entries_in_scope
    fm = ParityHarness::RpcDoubles.fileman
    iens = list(fm, "9999999.05", part: nil)
    assert_equal fm.fetch("9999999.05").keys.map(&:to_s).sort, iens.sort
  end

  def test_hash_xref_on_a_subfile_uses_the_member_ien_piece
    fm = {
      "9002226.02101" => {
        "1,9," => { ".01" => "MEMBER ONE", ".02" => "MEMBER ONE" },
        "2,9," => { ".01" => "MEMBER TWO", ".02" => "MEMBER TWO" }
      }
    }
    parent = ",9,"
    assert_equal [ "2" ], list(fm, "9002226.02101", part: "1", iens: parent)
    assert_equal %w[1 2], list(fm, "9002226.02101", part: nil, iens: parent).sort
  end

  def test_b_xref_still_prefix_matches_indexed_values
    fm = ParityHarness::RpcDoubles.fileman
    rows = ParityHarness::RpcDoubles.entries(fm, "9999999.05", "@;.01", "UNKNOWN", "B")
    assert rows.one?
    assert_equal "UNKNOWN", rows.first[:pieces].first
  end

  def test_filer_add_on_subfile_stores_at_sub_comma_parent_comma
    fm = { "9002226.02101" => {} }
    state = { fileman: fm }
    rows = [
      { file: "9002226.02101", field: ".01", iens: "+1,7,", value: "SYNTHETIC MEMBER" },
      { file: "9002226.02101", field: ".02", iens: "+1,7,", value: "SYNTHETIC MEMBER" }
    ]
    result = ParityHarness::RpcDoubles.apply_filer(state, mode: "ADD", rows: rows, iens: {})
    assert result[:success]
    assert fm["9002226.02101"].key?("1,7,"), "subfile row key must be sub,parent,"
    refute fm["9002226.02101"].key?("1,7,,7,")
    assert_equal "SYNTHETIC MEMBER", fm.dig("9002226.02101", "1,7,", ".01")
  end
end
