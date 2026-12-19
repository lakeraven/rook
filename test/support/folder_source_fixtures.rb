# frozen_string_literal: true

require "csv"
require "date"
require "digest"
require "fileutils"

# Shared builders for the folder-source tests (rook#288): mappings built in
# test with ReportMapping.new, synthetic CSV text, and a snapshot of every
# entry in a folder. Synthetic rows only.
module FolderSourceFixtures
  SOURCE = Rook::SourceDescriptor.new(id: "folder-reports-a", platform: :epic, channel: :report_extract)
  PRIMARY_SOURCE = Rook::SourceDescriptor.new(id: "folder-fhir", platform: :epic, channel: :primary_fhir)
  HEADER = %w[patient_id visit_date department_code dx_code dx_system].freeze

  module_function

  # A string-keyed mapping hash shaped like etc/report_mappings/encounters.yml.
  # A keyword left at :absent leaves that key out.
  def mapping_hash(name, load_mode: "append", file_pattern: :default, preamble_rows: :absent)
    data = {
      "name" => name,
      "version" => "1",
      "columns" => [
        { "name" => "patient_id", "type" => "text" },
        { "name" => "visit_date", "type" => "date", "format" => "%Y-%m-%d" },
        { "name" => "department_code", "type" => "text" },
        { "name" => "dx_code", "type" => "text" },
        { "name" => "dx_system", "type" => "text", "codes" => { "ICD-10-CM" => "http://hl7.org/fhir/sid/icd-10-cm" } }
      ],
      "resources" => [
        {
          "kind" => "encounter", "patient" => "patient_id", "date" => "visit_date",
          "key" => %w[patient_id visit_date department_code], "status" => "finished", "class" => "AMB"
        },
        {
          "kind" => "encounter_diagnosis", "patient" => "patient_id", "date" => "visit_date",
          "code" => "dx_code", "system" => "dx_system"
        }
      ]
    }
    data["load_mode"] = load_mode unless load_mode == :absent
    file_pattern = "#{name}_{period}.csv" if file_pattern == :default
    data["file_pattern"] = file_pattern unless file_pattern == :absent
    data["preamble_rows"] = preamble_rows unless preamble_rows == :absent
    data
  end

  def mapping(name, **options)
    Rook::Ingest::ReportMapping.new(mapping_hash(name, **options))
  end

  # One data row; +visit_date+ defaults to the file's period.
  def row(patient_id, visit_date, department_code: "SITE-01", dx_code: "E11.9")
    [ patient_id, visit_date, department_code, dx_code, "ICD-10-CM" ]
  end

  def csv_text(rows, header: HEADER, banner: [])
    CSV.generate do |out|
      banner.each { |line| out << line }
      out << header
      rows.each { |values| out << values }
    end
  end

  # Writes +name+ in +dir+ with a week of visits dated +period+, one per
  # patient. Returns the path.
  def write_week(dir, name, period, patients: [ "pt-0001" ], header: HEADER, banner: [])
    rows = patients.map { |patient| row(patient, period) }
    write_file(dir, name, csv_text(rows, header: header, banner: banner))
  end

  def write_file(dir, name, text)
    path = File.join(dir, name)
    File.binwrite(path, text)
    path
  end

  def sha256(path)
    Digest::SHA256.file(path).hexdigest
  end

  # A string-keyed ledger entry for +name+ as its bytes are now in +dir+,
  # with the given +period+ (which need not match the name).
  def ledger_entry(dir, mapping, name, period)
    path = File.join(dir, name)
    { "mapping" => mapping, "file" => name, "size" => File.size(path), "sha256" => sha256(path), "period" => period }
  end

  def ledger_of(*entries)
    Rook::Ingest::LoadLedger.from_h({ "version" => 1, "entries" => entries })
  end

  def encounters(resources)
    resources.select { |resource| resource["resourceType"] == "Encounter" }
  end

  def encounter_visits(resources)
    encounters(resources).map { |enc| [ enc.dig("subject", "reference"), enc.dig("period", "start") ] }.sort
  end

  def extracts(resources)
    resources.map { |resource| Rook::Ingest::TabularFeed.lineage(resource)[:extract] }.uniq.sort
  end

  def log_entry(log, file)
    log.entries.find { |entry| entry.file == file }
  end

  # Name, type, size, sha256, mtime and mode of every entry under +dir+,
  # recursively, never following a symlink.
  def snapshot(dir)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).reject { |rel| File.basename(rel) == "." }.sort.to_h do |rel|
      path = File.join(dir, rel)
      stat = File.lstat(path)
      digest = stat.file? ? sha256(path) : nil
      link = stat.symlink? ? File.readlink(path) : nil
      [ rel, [ stat.ftype, stat.size, digest, link, stat.mtime.to_r, stat.mode ] ]
    end
  end
end
