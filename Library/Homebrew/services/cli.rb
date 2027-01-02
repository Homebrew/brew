# typed: strict
# frozen_string_literal: true

require "system_command"

require "services/formula_wrapper"
require "fileutils"
require "utils/output"
require "services/cli/cleanup"
require "services/cli/service_file"
require "services/cli/start"
require "services/cli/stop"

module Homebrew
  module Services
    module Cli
      extend FileUtils
      extend Utils::Output::Mixin

      sig { returns(T.nilable(String)) }
      def self.sudo_service_user
        @sudo_service_user
      end

      sig { params(sudo_service_user: String).void }
      def self.sudo_service_user=(sudo_service_user)
        @sudo_service_user = T.let(sudo_service_user, T.nilable(String))
      end

      # Binary name.
      sig { returns(String) }
      def self.bin
        "brew services"
      end

      # Find all currently running services via launchctl list or systemctl list-units.
      sig { returns(T::Array[String]) }
      def self.running
        if System.launchctl?
          Utils.popen_read(System.launchctl, "list")
        else
          System::Systemctl.popen_read("list-units",
                                       "--type=service",
                                       "--state=running",
                                       "--no-pager",
                                       "--no-legend")
        end.chomp.split("\n").filter_map do |svc|
          svc[/(?:homebrew(?>\.mxcl)?|sh\.brew)\.#{HOMEBREW_PACKAGE_NAME_REGEX.source}(?=\s|\z)/o]
            &.delete_suffix(".service")
        end
      end

      # Check if formula has been found.
      sig { params(targets: T::Array[Services::FormulaWrapper]).returns(T::Boolean) }
      def self.check!(targets)
        raise UsageError, "Specify a formula name or use `--all`." if targets.empty?

        true
      end

      sig { params(service: Services::FormulaWrapper, running_status: String).returns(T::Boolean) }
      def self.report_service_running_or_loaded?(service, running_status:)
        running = service.pid?
        loaded_name = if running
          service.active_service_name
        else
          service.loaded_service_names.find { |name| name != service.service_name }
        end

        if loaded_name.present? && loaded_name != service.service_name
          if service.service_file_generated? && service.service_names.include?(loaded_name)
            puts "Service `#{service.name}` is already loaded as `#{loaded_name}`; " \
                 "a service label migration is pending. Use `#{bin} restart #{service.name}` " \
                 "to migrate to `#{service.service_name}`."
          else
            status = running ? running_status : "loaded"
            puts "Service `#{service.name}` already #{status} " \
                 "(label: #{loaded_name}), use `#{bin} restart #{service.name}` to restart."
          end
          return true
        end

        status = if running
          running_status
        elsif System.launchctl? && service.loaded_service_names.include?(service.service_name)
          "loaded"
        end
        return false if status.nil?

        puts "Service `#{service.name}` already #{status}, use `#{bin} restart #{service.name}` to restart."
        true
      end

      # Run a service as defined in the formula. This does not clean the service file like `start` does.
      sig {
        params(
          targets:      T::Array[Services::FormulaWrapper],
          service_file: T.nilable(String),
          verbose:      T::Boolean,
        ).void
      }
      def self.run(targets, service_file = nil, verbose: false)
        if service_file.present?
          file = Pathname.new service_file
          raise UsageError, "Service file #{file} does not exist." unless file.exist?
        end

        targets.each do |service|
          next if report_service_running_or_loaded?(service, running_status: "running")

          if System.root?
            puts "Service `#{service.name}` cannot be run as root."
            puts "Run it as your own user or use `brew services start #{service.name}`."
            next
          end

          service_load(service, file, enable: false)
        end
      end
    end
  end
end
