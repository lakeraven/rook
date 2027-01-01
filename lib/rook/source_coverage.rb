# frozen_string_literal: true

require "rook/source_descriptor"

module Rook
  # Which loaded source supplies each canonical NDW/GPRA data element in one
  # site's run (rook#158, ADR 0002). Absence of data is never verification:
  # a measure that needs an element no loaded source supplies cannot be
  # determined (see Rook::Crs::NationalGpraReport).
  #
  # ELEMENTS is the canonical vocabulary, in report order. Each source adapter
  # declares, as data next to it, the elements it supplies
  # (Ingest::ReportMapping::SUPPLIED_ELEMENTS, Ingest::BulkExport::SUPPLIED_ELEMENTS);
  # a run wraps each declared source in a Source, and a Source that failed to
  # load supplies nothing whatever it declared.
  #
  # +rows+ and +to_s+ list every element with the ids of the loaded sources
  # supplying it, or none, then each failed source. Frozen.
  class SourceCoverage
    ELEMENTS = {
      "patient-demographics" => "patient demographics",
      "ihs-beneficiary-class" => "IHS beneficiary classification",
      "gpra-community" => "GPRA community of residence",
      "encounters" => "encounters",
      "diagnoses" => "diagnoses",
      "problem-list" => "problem list",
      "allergies" => "allergies",
      "lab-results" => "lab results",
      "vital-signs" => "vital signs",
      "pregnancy-status" => "pregnancy status",
      "screenings" => "screenings",
      "procedures" => "procedures",
      "immunizations" => "immunizations"
    }.freeze

    # +elements+ in ELEMENTS order, without duplicates. Raises ArgumentError
    # for anything that is not an Array of known element ids.
    def self.ordered(elements)
      validate_elements!(elements)
      ELEMENTS.keys & elements
    end

    def self.validate_elements!(elements)
      raise ArgumentError, "elements must be an Array, got #{elements.class}" unless elements.is_a?(Array)

      unknown = elements.reject { |element| element.is_a?(String) && ELEMENTS.key?(element) }
      raise ArgumentError, "unknown data element(s) #{unknown.inspect}" unless unknown.empty?
    end

    # One declared source of a run: its descriptor, the elements it declares,
    # and whether it loaded. +loaded+ is exactly true or false.
    Source = Data.define(:descriptor, :elements, :loaded) do
      def initialize(descriptor:, elements:, loaded:)
        unless descriptor.is_a?(SourceDescriptor)
          raise ArgumentError, "descriptor must be a Rook::SourceDescriptor, got #{descriptor.class}"
        end
        SourceCoverage.validate_elements!(elements)
        repeated = elements.tally.select { |_, count| count > 1 }.keys
        raise ArgumentError, "element(s) declared more than once: #{repeated.inspect}" unless repeated.empty?
        raise ArgumentError, "loaded must be true or false, got #{loaded.inspect}" unless [ true, false ].include?(loaded)

        super(descriptor: descriptor, elements: elements.map { |element| element.dup.freeze }.freeze, loaded: loaded)
      end

      def loaded? = loaded

      # The declared elements when loaded; a failed source supplies nothing.
      def supplied_elements
        loaded ? elements : []
      end
    end

    def initialize(sources)
      unless sources.is_a?(Array) && sources.all?(Source)
        raise ArgumentError, "sources must be an Array of Rook::SourceCoverage::Source"
      end

      repeated = sources.map { |source| source.descriptor.id }.tally.select { |_, count| count > 1 }.keys
      raise ArgumentError, "source id(s) given more than once: #{repeated.join(', ')}" unless repeated.empty?

      @sources = sources.dup.freeze
      freeze
    end

    # Descriptors of the loaded sources supplying +element+, in the order
    # given; [] means none.
    def suppliers(element)
      validate_element!(element)
      @sources.select { |source| source.supplied_elements.include?(element) }.map(&:descriptor)
    end

    def supplied?(element)
      !suppliers(element).empty?
    end

    # The given elements no loaded source supplies, in ELEMENTS order.
    def uncovered(elements)
      SourceCoverage.ordered(elements).reject { |element| supplied?(element) }
    end

    def failed_sources
      @sources.reject(&:loaded?).map(&:descriptor)
    end

    # [element id, [source ids]] per ELEMENTS id, in ELEMENTS order.
    def rows
      ELEMENTS.keys.map { |element| [ element, suppliers(element).map(&:id) ] }
    end

    def to_s
      lines = rows.map do |element, ids|
        "#{ELEMENTS.fetch(element)}: #{ids.empty? ? 'none' : ids.join(', ')}"
      end
      lines.concat(failed_sources.map { |descriptor| "failed to load: #{descriptor.id} (supplies nothing)" })
      lines.join("\n")
    end

    private

    def validate_element!(element)
      return if element.is_a?(String) && ELEMENTS.key?(element)

      raise ArgumentError, "unknown data element #{element.inspect}"
    end
  end
end
