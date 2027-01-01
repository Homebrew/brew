# typed: strict
# frozen_string_literal: true

require "shellwords"
require "source_location"
require "stringio"
require "system_command"
require "tap"
require "timeout"
require "utils/output"
require "style/check"
require "style/linters"
require "style/packages"
require "style/rubocop"
require "style/shell"

module Homebrew
  # Helper module for running RuboCop.
  module Style
    extend Utils::Output::Mixin
    extend SystemCommand::Mixin

    # Checks style for a list of files, printing simple RuboCop output.
    # Returns true if violations were found, false otherwise.
    sig {
      params(
        files:       T::Array[Pathname],
        fix:         T::Boolean,
        todo:        T::Boolean,
        except_cops: T.nilable(T::Array[String]),
        only_cops:   T.nilable(T::Array[String]),
        reset_cache: T::Boolean,
        debug:       T::Boolean,
        verbose:     T::Boolean,
      ).returns(T::Boolean)
    }
    def self.check_style_and_print(files, fix: false, todo: false, except_cops: nil, only_cops: nil,
                                   reset_cache: false, debug: false, verbose: false)
      success = check_style_impl(files, :print, fix:, todo:, except_cops:, only_cops:,
                                 reset_cache:, debug:, verbose:)

      if GitHub::Actions.env_set? && !success
        check_style_json(
          files, fix:, todo:, except_cops:, only_cops:, reset_cache:, debug:, verbose:
        ).each do |path, offenses|
          offenses.each do |o|
            line = o.location.line
            column = o.location.column

            annotation = GitHub::Actions::Annotation.new(:error, o.message, file: path, line:, column:)
            puts annotation if annotation.relevant?
          end
        end
      end

      T.cast(success, T::Boolean)
    end

    # Checks style for a list of files, returning results as an {Offenses}
    # object parsed from its JSON output.
    sig {
      params(
        files:       T::Array[Pathname],
        fix:         T::Boolean,
        todo:        T::Boolean,
        except_cops: T.nilable(T::Array[String]),
        only_cops:   T.nilable(T::Array[String]),
        reset_cache: T::Boolean,
        debug:       T::Boolean,
        verbose:     T::Boolean,
      ).returns(Offenses)
    }
    def self.check_style_json(files, fix: false, todo: false, except_cops: nil, only_cops: nil,
                              reset_cache: false, debug: false, verbose: false)
      result = check_style_impl(files, :json, fix:, todo:, except_cops:, only_cops:,
                              reset_cache:, debug:, verbose:)
      T.cast(result, Offenses)
    end

    sig { params(result: SystemCommand::Result).returns(T.untyped) }
    def self.json_result!(result)
      # An exit status of 1 just means violations were found; other numbers mean
      # execution errors.
      # JSON needs to be at least 2 characters.
      result.assert_success! if !(0..1).cover?(result.status.exitstatus) || result.stdout.length < 2

      JSON.parse(result.stdout)
    end

    # Collection of style offenses.
    class Offenses
      include Enumerable
      extend T::Generic

      Elem = type_member(:out) { { fixed: Offense } }

      sig { params(paths: T::Array[T::Hash[String, T.untyped]]).void }
      def initialize(paths)
        @offenses = T.let({}, T::Hash[Pathname, T::Array[Offense]])
        paths.each do |f|
          next if f["offenses"].empty?

          path = Pathname(f["path"]).realpath
          @offenses[path] = f["offenses"].map { |x| Offense.new(x) }
        end
      end

      sig { params(path: T.any(String, Pathname)).returns(T::Array[Offense]) }
      def for_path(path)
        @offenses.fetch(Pathname(path), [])
      end

      # `Enumerable#each` has a generic block type incompatible with the specific
      # `[Pathname, T::Array[Offense]]` pairs this Hash-backed class yields.
      # rubocop:disable Sorbet/AllowIncompatibleOverride
      sig {
        override(allow_incompatible: true)
          .params(block: T.proc.params(arg0: [Pathname, T::Array[Homebrew::Style::Offense]]).returns(BasicObject))
          .returns(T.untyped)
      }
      # rubocop:enable Sorbet/AllowIncompatibleOverride
      def each(&block)
        @offenses.each(&block)
      end
    end

    # A style offense.
    class Offense
      sig { returns(String) }
      attr_reader :message

      sig { returns(T.nilable(String)) }
      attr_reader :severity, :cop_name

      sig { returns(T::Boolean) }
      attr_reader :corrected

      sig { returns(SourceLocation) }
      attr_reader :location

      sig { params(json: T::Hash[String, T.untyped]).void }
      def initialize(json)
        @severity = T.let(json["severity"], T.nilable(String))
        @message = T.let(json.fetch("message"), String)
        @cop_name = T.let(json["cop_name"], T.nilable(String))
        @corrected = T.let(json["corrected"], T::Boolean)
        location = json.fetch("location")
        source_location = SourceLocation.new(location.fetch("line"), location["column"])
        @location = T.let(source_location, SourceLocation)
      end

      sig { returns(T::Boolean) }
      def corrected?
        @corrected
      end
    end
  end
end
