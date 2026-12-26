# typed: strict
# frozen_string_literal: true

require "utils/output"

# Wrapper for a formula to handle service-related stuff like parsing and
# generating the service/plist files.
module Homebrew
  module Services
    class FormulaWrapper
      include Utils::Output::Mixin

      # Access the `Formula` instance.
      sig { returns(Formula) }
      attr_reader :formula

      # Create a new `Service` instance from either a path or label.
      sig { params(path_or_label: T.any(Pathname, String)).returns(T.nilable(FormulaWrapper)) }
      def self.from(path_or_label)
        label = path_or_label.to_s.sub(/\.(?:plist|service)\z/, "")
        match = label.match(path_or_label_regex)
        return unless match

        service_name = match[1]
        formula_name = match[2]
        return if service_name.nil? || formula_name.nil?

        begin
          new(Formulary.factory(formula_name), service_name:)
        rescue
          nil
        end
      end

      sig { params(file: T.nilable(T.any(Pathname, String))).returns(T.nilable(String)) }
      def self.service_file_label(file)
        return if file.nil? || !File.file?(file)

        require "plist"
        plist = begin
          Plist.parse_xml(file, marshal: false)
        rescue
          nil
        end
        if plist.nil? && File.binread(file, 8) == "bplist00"
          require "system_command"
          result = SystemCommand.run(
            "/usr/bin/plutil",
            args:         ["-convert", "xml1", "-o", "-", file],
            print_stderr: false,
          )
          plist = result.plist if result.success?
        end
        label = plist["Label"] if plist
        label if label.is_a?(String) && label.present?
      rescue
        nil
      end

      # Initialize a new `Service` instance with supplied formula.
      sig { params(formula: Formula, service_name: T.nilable(String)).void }
      def initialize(formula, service_name: nil)
        @service_name = T.let(nil, T.nilable(String))
        @service_names = T.let(nil, T.nilable(T::Array[String]))
        @service_files = T.let(nil, T.nilable(T::Array[Pathname]))
        @service_startup = T.let(nil, T.nilable(T::Boolean))

        @formula = formula
        @service_name_override = service_name
        @status_output_success_type = T.let(nil, T.nilable(StatusOutputSuccessType))
        @loaded_service_names = T.let(nil, T.nilable(T::Array[String]))

        return if System.launchctl? || System.systemctl?

        raise UsageError, System::MISSING_DAEMON_MANAGER_EXCEPTION_MESSAGE
      end

      # Delegate access to `formula.name`.
      sig { returns(String) }
      def name
        @name ||= T.let(formula.name, T.nilable(String))
      end

      # Delegate access to `formula.service?`.
      sig { returns(T::Boolean) }
      def service?
        @service ||= T.let(formula.service?, T.nilable(T::Boolean))
      end

      # Delegate access to `formula.service.timed?`.
      sig { returns(T::Boolean) }
      def timed?
        return @timed unless @timed.nil?

        timed = service? && load_service.timed?
        @timed = T.let(timed, T.nilable(T::Boolean))
        @timed ||= false
      end

      # Delegate access to `formula.service.keep_alive?`.
      sig { returns(T::Boolean) }
      def keep_alive?
        return @keep_alive unless @keep_alive.nil?

        keep_alive = service? && load_service.keep_alive?
        @keep_alive = T.let(keep_alive, T.nilable(T::Boolean))
        @keep_alive ||= false
      end

      sig { returns(T::Array[Pathname]) }
      def path_dirs
        return [] unless service?

        load_service.path_dirs
      end

      private

      sig { returns(Regexp) }
      private_class_method def self.path_or_label_regex
        /((?:homebrew(?>\.mxcl)?|sh\.brew)\.(#{HOMEBREW_PACKAGE_NAME_REGEX.source}))\z/o
      end

      class StatusOutputSuccessType
        sig { returns(String) }
        attr_reader :output

        sig { returns(T::Boolean) }
        attr_reader :success

        sig { returns(Symbol) }
        attr_reader :type

        sig { returns(String) }
        attr_reader :service_name

        sig { params(output: String, success: T::Boolean, type: Symbol, service_name: String).void }
        def initialize(output, success, type, service_name)
          @output = output
          @success = success
          @type = type
          @service_name = service_name
        end
      end
    end

    require_relative "formula_wrapper/files"
    require_relative "formula_wrapper/registration"
    require_relative "formula_wrapper/output"
    require_relative "formula_wrapper/status"
  end
end
