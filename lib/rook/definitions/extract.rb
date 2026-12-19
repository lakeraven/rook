# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module Rook
  module Definitions
    # Turns a pinned text rendering of a published measure document into the
    # files under definitions/<program>/<release>/: one YAML file per topic,
    # populations.yaml, index.yaml, <release>.json and <release>.lock.json.
    #
    # Program-specific parsing sits behind a layout, one per program and release
    # layout, registered with Extract.register. A release registered with `committed: false`
    # is known to the extractor (it can be extracted, and fails closed while its inputs are
    # missing) but its definitions are not committed yet, so Lock demands no lock for it and any
    # file under it stays unlisted. This is declared at registration, never inferred from the
    # files on disk, so deleting a committed release's files and lock still fails. A layout responds to:
    #
    #   default_rendering, default_provenance  paths of the committed inputs
    #   rendering_name                         the rendering's file name, recorded in every file
    #   recorded_sha256(provenance_text)       the rendering sha256 the provenance note records
    #   project_fhir_measures?                 optional; true when the release also projects FHIR Measures
    #   hand_written                           names (under <release>/) of files kept by hand but locked
    #   parse(text, program:, release:, source:)
    #                                          {"populations" => Hash, "topics" => [Hash, ...]}
    #
    # Everything is built in memory; `out` is written only when all of it was built.
    class Extract
      DEFINITIONS_ROOT = File.expand_path("../../../definitions", __dir__)

      @layouts = {}

      class << self
        def register(program:, release:, layout:, committed: true)
          @layouts[[ program, release ]] = { layout: layout, committed: committed }
        end

        # The registered [program, release] pairs.
        def registered = @layouts.keys

        # The registered pairs whose definitions are committed (and so locked).
        def committed = @layouts.select { |_, entry| entry[:committed] }.keys

        def programs = registered.map(&:first).uniq.sort

        def layout_for(program, release)
          entry = @layouts.fetch([ program, release ]) do
            known = @layouts.keys.select { |known_program, _| known_program == program }.map(&:last)
            raise ExtractionError, "unknown program #{program.inspect}" if known.empty?

            raise ExtractionError, "unknown release #{release.inspect} of #{program} (known: #{known.sort.join(', ')})"
          end
          entry.fetch(:layout)
        end

        # Writes the release under `out` and returns the sorted paths written, relative to `out`.
        # `skipped` (an Array) receives one entry per topic left out of the FHIR projection.
        # `hand_written_root` is the definitions/ directory that holds the hand-written files the
        # lock pins (source.yaml); it defaults to the repository's own.
        def call(program:, release:, out:, rendering: nil, provenance: nil, hand_written_root: DEFINITIONS_ROOT,
                 skipped: [])
          new(program, release, rendering, provenance, hand_written_root, skipped).write(out)
        end

        # The files of the release as { path relative to definitions/ => bytes }, without writing any.
        def build(program:, release:, rendering: nil, provenance: nil, hand_written_root: DEFINITIONS_ROOT,
                  skipped: [])
          new(program, release, rendering, provenance, hand_written_root, skipped).build
        end
      end

      def initialize(program, release, rendering, provenance, hand_written_root, skipped = [])
        @program = program
        @release = release
        @layout = self.class.layout_for(program, release)
        @rendering = rendering || @layout.default_rendering
        @provenance = provenance || @layout.default_provenance
        @hand_written_root = hand_written_root
        @skipped = skipped
      end

      def write(out)
        files = build
        files.each do |rel, bytes|
          path = File.join(out, rel)
          FileUtils.mkdir_p(File.dirname(path))
          File.binwrite(path, bytes)
        end
        files.keys.sort
      end

      def build
        text = verified_rendering
        documents = @layout.parse(text, program: @program, release: @release, source: source)
        topics = documents.fetch("topics")
        populations = documents.fetch("populations")
        index = index_document(topics)
        files = {}
        topics.each { |topic| files["#{release_dir}/#{topic.fetch('slug')}.yaml"] = YamlWriter.dump(topic) }
        files["#{release_dir}/populations.yaml"] = YamlWriter.dump(populations)
        files["#{release_dir}/index.yaml"] = YamlWriter.dump(index)
        add_fhir_measures(files)
        files["#{release_dir}.json"] = "#{JSON.pretty_generate(release_document(populations, index, topics))}\n"
        files["#{release_dir}.lock.json"] = Lock.build(release: @release, files: lock_inputs(files))
        files.sort.to_h
      end

      private

      def release_dir = "#{@program}/#{@release}"

      # FHIR Measures (rook#236) for a layout that projects them, from the in-memory YAML and the
      # hand-written source.yaml. Topics left out are appended to the caller's `skipped` list, never silently lost.
      def add_fhir_measures(files)
        return unless @layout.respond_to?(:project_fhir_measures?) && @layout.project_fhir_measures?

        documents = files.to_h { |rel, bytes| [ rel.delete_prefix("#{release_dir}/"), bytes ] }
                         .select { |name, _| name.end_with?(".yaml") && !name.include?("/") }
        documents["source.yaml"] = read_hand_written("source.yaml") if @layout.hand_written.include?("source.yaml")
        committed = self.class.committed.select { |program, _| program == @program }.map(&:last)
        projection = FhirMeasure.project(program: @program, release: @release,
                                         status: FhirMeasure.status_for(@release, committed),
                                         documents: documents)
        @skipped.concat(projection.skipped)
        projection.files.each { |name, bytes| files["#{release_dir}/#{name}"] = bytes }
      end

      def read_hand_written(name)
        path = File.join(@hand_written_root, release_dir, name)
        File.file?(path) ? File.read(path, encoding: Encoding::UTF_8) : nil
      end

      def sha256
        @sha256 ||= @layout.recorded_sha256(read(@provenance, "provenance note"))
      end

      def source
        {
          "file" => @layout.rendering_name,
          "sha256" => sha256,
          "extractor" => { "tool" => EXTRACTOR_TOOL, "version" => EXTRACTOR_VERSION }
        }
      end

      def read(path, what)
        raise ExtractionError, "#{what} #{path} does not exist" unless File.file?(path)

        text = File.binread(path).force_encoding(Encoding::UTF_8)
        raise ExtractionError, "#{what} #{path} is not valid UTF-8 text" unless text.valid_encoding?

        text
      end

      # The rendering text, only when its sha256 is the one the provenance note records.
      def verified_rendering
        text = read(@rendering, "rendering")
        actual = Digest::SHA256.hexdigest(text.b)
        return text if actual == sha256

        raise ExtractionError,
              "rendering #{File.basename(@rendering)} is not the pinned one: the provenance note records " \
              "sha256 #{sha256} but the file read has sha256 #{actual}; nothing written"
      end

      def index_document(topics)
        {
          "schema_version" => SCHEMA_VERSION,
          "kind" => "index",
          "program" => @program,
          "release" => @release,
          "source" => source,
          "topics" => topics.map { |topic| index_entry(topic) }
        }
      end

      def index_entry(topic)
        markers = (topic.fetch("denominators") + topic.fetch("numerators")).filter_map { |clause| clause["marker"] }
        {
          "slug" => topic.fetch("slug"),
          "file" => "#{topic.fetch('slug')}.yaml",
          "section" => topic.fetch("section"),
          "title" => topic.fetch("title"),
          "group" => topic.fetch("group"),
          "markers" => markers.uniq.sort
        }
      end

      def release_document(populations, index, topics)
        {
          "schema_version" => SCHEMA_VERSION,
          "kind" => "release",
          "program" => @program,
          "release" => @release,
          "source" => source,
          "populations" => populations,
          "index" => index,
          "topics" => topics
        }
      end

      # Every file of the release, as path under <program>/ => bytes: the generated ones
      # and the hand-written ones the layout names, read from the definitions/ directory.
      def lock_inputs(files)
        inputs = files.to_h { |rel, bytes| [ rel.delete_prefix("#{@program}/"), bytes ] }
        @layout.hand_written.each do |name|
          path = File.join(@hand_written_root, release_dir, name)
          raise ExtractionError, "hand-written #{release_dir}/#{name} is missing from #{@hand_written_root}" unless File.file?(path)

          inputs["#{@release}/#{name}"] = File.binread(path)
        end
        inputs
      end
    end
  end
end
