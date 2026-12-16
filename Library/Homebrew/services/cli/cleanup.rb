# typed: strict
# frozen_string_literal: true

module Homebrew
  module Services
    module Cli
      # Kill services that don't have a service file
      sig { returns(T::Array[String]) }
      def self.kill_orphaned_services
        cleaned_labels = []
        cleaned_services = []
        running.each do |label|
          if (service = FormulaWrapper.from(label))
            unless service.dest.file?
              cleaned_labels << label
              cleaned_services << service
            end
          else
            opoo "Service #{label} not managed by `#{bin}` => skipping"
          end
        end
        kill(cleaned_services)
        cleaned_labels
      end

      sig { returns(T::Array[String]) }
      def self.remove_unused_service_files
        cleaned = []
        running_services = running
        System.path.glob("{homebrew.*,sh.brew.*}.{plist,service,timer}").each do |file|
          label = FormulaWrapper.service_file_label(file) if file.extname.casecmp?(".plist")
          service_name = label || File.basename(file).sub(/\.(?:plist|service|timer)$/i, "")
          next if running_services.include?(service_name)
          next if System.systemctl? && !file.extname.casecmp?(".plist") &&
                  System::Systemctl.quiet_run("status", "#{service_name}.timer")
          next if label && System.launchctl? && System.launchctl_service_running?(label)

          puts "Removing unused service file: #{file}"
          rm file
          cleaned << file.to_s
        end

        cleaned
      end

      sig {
        params(
          service:        Services::FormulaWrapper,
          disabled_units: T::Array[String],
        ).void
      }
      private_class_method def self.remove_service_files(service, disabled_units: [])
        files = service.destinations
        files += service.timer_destinations if System.systemctl? && service.timed?
        files.each do |file|
          next unless file.exist?

          unit_name = file.basename.to_s
          if System.systemctl? && disabled_units.exclude?(unit_name)
            System::Systemctl.quiet_run("disable", unit_name)
          end
          rm file
        end
      end

      # Stop a service but keep it registered.
      sig { params(targets: T::Array[Services::FormulaWrapper], verbose: T::Boolean).void }
      def self.kill(targets, verbose: false)
        targets.each do |service|
          if !service.pid?
            puts "Service `#{service.name}` is not started."
          elsif service.keep_alive?
            puts "Service `#{service.name}` is set to automatically restart and can't be killed."
          else
            puts "Killing `#{service.name}`... (might take a while)"
            killed_service_names = service.loaded_service_names.presence || [service.active_service_name]
            if System.systemctl?
              killed_service_names.each { |service_name| System::Systemctl.quiet_run("stop", service_name) }
            elsif System.launchctl?
              killed_service_names.each do |service_name|
                SystemCommand.quiet_system System.launchctl, "stop", service_name
              end
            end
            service.reset_cache!

            if service.pid?
              opoo "Unable to kill `#{service.name}` (label: #{killed_service_names.join(", ")})"
            else
              ohai "Successfully killed `#{service.name}` (label: #{killed_service_names.join(", ")})"
            end
          end
        end
      end
    end
  end
end
