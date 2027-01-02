# typed: strict
# frozen_string_literal: true

module Homebrew
  module Services
    class FormulaWrapper
      private

      # The purpose of this function is to lazy load the Homebrew::Service class
      # and avoid nameclashes with the current Service module.
      # It should be used instead of calling formula.service directly.
      sig { returns(Homebrew::Service) }
      def load_service
        require "formula"

        keg = formula.any_installed_keg
        return formula.service if keg.nil? || keg.version == formula.pkg_version

        # The selected formula's service may not work with the installed version.
        service = Formulary.from_keg(keg).service
        service.name(macos: service_name, linux: service_name)
        service
      rescue FormulaUnavailableError
        # The keg's formula may be missing or use DSL that has since been removed.
        formula.service
      end

      sig { returns(T::Array[String]) }
      def launchctl_service_names
        return service_names if @service_name_override

        source_files = service_files
        files = source_files + destinations
        source_dir = service_file.dirname
        if source_files.none?(&:exist?) && source_dir.directory? && (package_file = source_dir.glob("*.plist").first)
          files << package_file
        end
        file_labels = files.uniq.filter_map { |file| self.class.service_file_label(file) }

        (service_names + file_labels).uniq
      end

      sig { returns(StatusOutputSuccessType) }
      def status_output_success_type
        result = T.let(nil, T.nilable(StatusOutputSuccessType))
        @status_output_success_type ||= if System.launchctl?
          launchctl_service_names.each do |name|
            output, success, type = System.launchctl_find_service(name)
            next unless success

            candidate = StatusOutputSuccessType.new(output, success, type, name)
            result ||= candidate
            if status_pid(candidate)&.positive?
              result = candidate
              break
            end
          end
          result || StatusOutputSuccessType.new("", false, :launchctl_list, service_name)
        else # System.systemctl?
          systemctl_status
        end
      end

      sig { returns(StatusOutputSuccessType) }
      def systemctl_status
        result = T.let(nil, T.nilable(StatusOutputSuccessType))
        (loaded_service_names + service_names).uniq.each do |name|
          cmd = ["status", service_file_basename(name)]
          output = System::Systemctl.popen_read(*cmd).chomp
          success = ($CHILD_STATUS&.success? || false) && output.present?
          odebug [System::Systemctl.executable, System::Systemctl.scope, *cmd].join(" "), output
          candidate = StatusOutputSuccessType.new(output, success, :systemctl, name)
          result ||= candidate if output.present?
          if status_pid(candidate)&.positive?
            result = candidate
            break
          end
        end
        result || StatusOutputSuccessType.new("", false, :systemctl, service_name)
      end

      sig { params(result: StatusOutputSuccessType).returns(T.nilable(Integer)) }
      def status_pid(result)
        match = result.output.match(pid_regex(result.type))
        match[1].to_i if match
      end

      sig { returns(String) }
      def status_output
        status_output_success_type.output
      end

      sig { returns(Symbol) }
      def status_type
        status_output_success_type.type
      end

      sig { params(status_type: Symbol).returns(Regexp) }
      def exit_code_regex(status_type)
        @exit_code_regex ||= T.let({
          launchctl_list:  /"LastExitStatus"\ =\ ([0-9]*);/,
          launchctl_print: /last exit code = ([0-9]+)/,
          systemctl:       /\(code=exited, status=([0-9]*)\)|\(dead\)/,
        }, T.nilable(T::Hash[Symbol, Regexp]))
        @exit_code_regex.fetch(status_type)
      end

      sig { params(status_type: Symbol).returns(Regexp) }
      def pid_regex(status_type)
        @pid_regex ||= T.let({
          launchctl_list:  /"PID"\ =\ ([0-9]*);/,
          launchctl_print: /pid = ([0-9]+)/,
          systemctl:       /Main PID: ([0-9]*) \((?!code=)/,
        }, T.nilable(T::Hash[Symbol, Regexp]))
        @pid_regex.fetch(status_type)
      end

      sig { params(status_type: Symbol).returns(Regexp) }
      def loaded_file_regex(status_type)
        @loaded_file_regex ||= T.let({
          launchctl_list:  //, # not available
          launchctl_print: /path = (.*)/,
          systemctl:       /Loaded: .*? \((.*);/,
        }, T.nilable(T::Hash[Symbol, Regexp]))
        @loaded_file_regex.fetch(status_type)
      end
    end
  end
end
