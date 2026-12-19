# frozen_string_literal: true

require "optparse"

module Rook
  module Definitions
    # bin/measure-definitions and the rake tasks run this one entry point.
    #
    #   measure-definitions extract <program> <release> [--out DIR] [--rendering PATH] [--provenance PATH]
    #   measure-definitions check <program> <release> [--root DIR] [--rendering PATH] [--provenance PATH]
    #   measure-definitions lock [--root DIR]
    #
    # extract writes definitions/ (or DIR); check re-extracts in memory and names each
    # committed file that differs, is missing, or is not an extractor output of the release,
    # and each file the locks (the release lock and the shared definitions.lock.json) do not
    # match or that no lock pins; lock writes definitions.lock.json, which pins the fixed set of
    # shared files (LICENSE, README.md, the schema, each program's program.yaml).
    # All print errors to stderr and exit non-zero; a failed extract writes nothing. When a topic
    # is left out of the FHIR Measures, extract still writes the rest, prints `not generated: ...`
    # for each topic and exits 1.
    class Cli
      USAGE = <<~TEXT
        usage: measure-definitions extract <program> <release> [--out DIR] [--rendering PATH] [--provenance PATH]
               measure-definitions check <program> <release> [--root DIR] [--rendering PATH] [--provenance PATH]
               measure-definitions lock [--root DIR]
      TEXT

      def self.run(argv, stdout: $stdout, stderr: $stderr)
        new(stdout, stderr).run(argv)
      end

      def initialize(stdout, stderr)
        @stdout = stdout
        @stderr = stderr
      end

      def run(argv)
        argv = argv.dup
        command = argv.shift
        options = {}
        parser = option_parser(options)
        args = parser.parse(argv)
        return usage unless (%w[extract check].include?(command) && args.size == 2) || (command == "lock" && args.empty?)

        send(command, *args, options)
      rescue OptionParser::ParseError => e
        @stderr.puts("measure-definitions: #{e.message}")
        usage
      rescue ExtractionError => e
        @stderr.puts("measure-definitions: #{e.message}")
        1
      end

      private

      def option_parser(options)
        OptionParser.new do |o|
          o.on("--out DIR") { |dir| options[:root] = dir }
          o.on("--root DIR") { |dir| options[:root] = dir }
          o.on("--rendering PATH") { |path| options[:rendering] = path }
          o.on("--provenance PATH") { |path| options[:provenance] = path }
        end
      end

      def usage
        @stderr.print(USAGE)
        2
      end

      def extract(program, release, options)
        root = options[:root] || Extract::DEFINITIONS_ROOT
        skipped = []
        written = Extract.call(program: program, release: release, out: root, skipped: skipped,
                               hand_written_root: hand_written_root(root, program, release),
                               rendering: options[:rendering], provenance: options[:provenance])
        skipped.each { |entry| @stderr.puts("not generated: #{entry}") }
        @stdout.puts("wrote #{written.size} files under #{root}")
        skipped.empty? ? 0 : 1
      end

      # The hand-written files (source.yaml) are read from DIR when it holds them, as `check` does;
      # an empty output directory falls back to the repository's own.
      def hand_written_root(root, program, release)
        File.file?(File.join(root, program, release, "source.yaml")) ? root : Extract::DEFINITIONS_ROOT
      end

      def check(program, release, options)
        root = options[:root] || Extract::DEFINITIONS_ROOT
        skipped = []
        files = Extract.build(program: program, release: release, rendering: options[:rendering],
                              provenance: options[:provenance], hand_written_root: root, skipped: skipped)
        differing = files.filter_map do |rel, bytes|
          path = File.join(root, rel)
          if !File.file?(path) then "#{rel}: is not committed"
          elsif File.binread(path) != bytes.b then "#{rel}: differs from a fresh extraction"
          end
        end
        differing.concat(Lock.offenses(root))
        differing.concat(skipped.map { |entry| "not generated: #{entry}" })
        if differing.empty?
          @stdout.puts("#{program} #{release}: #{files.size} files match a fresh extraction; the locks hold")
          return 0
        end

        @stderr.puts(differing.uniq)
        @stderr.puts("re-run: measure-definitions extract #{program} #{release}, then measure-definitions lock")
        1
      end

      def lock(options)
        root = options[:root] || Extract::DEFINITIONS_ROOT
        path = Lock.write_shared(root)
        @stdout.puts("wrote #{path}")
        0
      end
    end
  end
end
