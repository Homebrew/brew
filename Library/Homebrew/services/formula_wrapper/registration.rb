# typed: strict
# frozen_string_literal: true

module Homebrew
  module Services
    class FormulaWrapper
      # Whether the service should be launched at startup
      sig { returns(T::Boolean) }
      def service_startup?
        @service_startup ||= if service?
          load_service.requires_root?
        else
          false
        end
      end

      # Returns `true` if any version of the formula is installed.
      sig { returns(T::Boolean) }
      def installed?
        formula.any_version_installed?
      end

      sig { void }
      def reset_cache!
        @status_output_success_type = nil
        @loaded_service_names = nil
      end

      # Returns `true` if the service is loaded, else false.
      sig { params(cached: T::Boolean).returns(T::Boolean) }
      def loaded?(cached: false)
        reset_cache! unless cached

        if System.launchctl?
          status_output_success_type.success
        else # System.systemctl?
          loaded_service_names.present?
        end
      end

      sig { returns(T::Array[String]) }
      def loaded_service_names
        @loaded_service_names ||= if System.systemctl?
          service_names.select do |name|
            (timed? && System::Systemctl.quiet_run("status", "#{name}.timer")) ||
              System::Systemctl.quiet_run("status", "#{name}.service")
          end
        elsif System.launchctl?
          launchctl_service_names.select { |name| System.launchctl_service_running?(name) }
        else
          []
        end
      end

      sig { returns(String) }
      def active_service_name
        status_output_success_type.service_name
      end

      # Returns `true` if service is present (e.g. .plist is present in boot or user service path), else `false`
      # Accepts `type` with values `:root` for boot path or `:user` for user path.
      sig { params(type: T.nilable(Symbol)).returns(T::Boolean) }
      def service_file_present?(type: nil)
        case type
        when :root
          boot_path_service_file_present?
        when :user
          user_path_service_file_present?
        else
          boot_path_service_file_present? || user_path_service_file_present?
        end
      end

      sig { returns(T.nilable(String)) }
      def owner
        if System.launchctl? && registered_destination.exist?
          # read the username from the plist file
          require "plist"
          plist = begin
            Plist.parse_xml(registered_destination.read, marshal: false)
          rescue
            nil
          end
          plist_username = plist["UserName"] if plist

          return plist_username if plist_username.present?
          return "root" if registered_destination.dirname == System.boot_path
          return System.user if registered_destination.dirname == System.user_path
        end
        return "root" if boot_path_service_file_present?
        return System.user if user_path_service_file_present?

        nil
      end

      private

      sig { returns(T::Boolean) }
      def boot_path_service_file_present?
        boot_path = System.boot_path
        return false if boot_path.blank?

        service_names.any? { |name| (boot_path/service_file_basename(name)).exist? }
      end

      sig { returns(T::Boolean) }
      def user_path_service_file_present?
        user_path = System.user_path
        return false if user_path.blank?

        service_names.any? { |name| (user_path/service_file_basename(name)).exist? }
      end
    end
  end
end
