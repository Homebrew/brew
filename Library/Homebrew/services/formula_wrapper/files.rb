# typed: strict
# frozen_string_literal: true

module Homebrew
  module Services
    class FormulaWrapper
      sig { returns(T::Boolean) }
      def service_file_generated?
        service? && load_service.command?
      end

      # service_name delegates with formula.plist_name or formula.service_name
      # for systemd (e.g., `sh.brew.<formula>`).
      sig { returns(String) }
      def service_name
        @service_name ||= if System.launchctl?
          @service_name_override || formula.plist_name
        else # System.systemctl?
          @service_name_override || formula.service_name
        end
      end

      sig { returns(T::Array[String]) }
      def service_names
        @service_names ||= if @service_name_override
          [@service_name_override]
        elsif System.launchctl?
          formula.plist_names
        else # System.systemctl?
          formula.service_names
        end
      end

      # service_file delegates with formula.launchd_service_path or formula.systemd_service_path for systemd.
      sig { returns(Pathname) }
      def service_file
        service_files.fetch(0)
      end

      sig { returns(T::Array[Pathname]) }
      def service_files
        @service_files ||= if System.launchctl?
          formula.launchd_service_paths
        else # System.systemctl?
          formula.systemd_service_paths
        end
      end

      sig { returns(Pathname) }
      def source_service_file
        service_files.find(&:exist?) || service_file
      end

      sig { returns(Pathname) }
      def timer_file
        files = formula.systemd_timer_paths
        files.find(&:exist?) || files.fetch(0)
      end

      sig { returns(String) }
      def timer_name
        "#{service_name}.timer"
      end

      sig { returns(Pathname) }
      def timer_dest
        timer_destinations.fetch(0)
      end

      sig { returns(T::Array[Pathname]) }
      def timer_destinations
        service_names.map { |name| dest_dir/"#{name}.timer" }
      end

      # Path to destination service directory. If run as root, it's `boot_path`, else `user_path`.
      sig { returns(Pathname) }
      def dest_dir
        System.root? ? System.boot_path : System.user_path
      end

      # Path to destination service. If run as root, it's in `boot_path`, else `user_path`.
      sig { returns(Pathname) }
      def dest
        destinations.fetch(0)
      end

      sig { returns(T::Array[Pathname]) }
      def destinations
        service_names.map { |name| dest_dir/service_file_basename(name) }
      end

      sig { returns(Pathname) }
      def registered_destination
        active_destination = dest_dir/service_file_basename(active_service_name)
        return active_destination if active_destination.exist?

        destinations.find(&:exist?) || dest
      end

      private

      sig { params(name: String).returns(String) }
      def service_file_basename(name)
        extension = System.launchctl? ? ".plist" : ".service"
        "#{name}#{extension}"
      end
    end
  end
end
