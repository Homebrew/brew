# typed: strict
# frozen_string_literal: true

module Homebrew
  module Services
    module Cli
      # Stop a service and unload it.
      sig {
        params(targets: T::Array[Services::FormulaWrapper], verbose: T::Boolean, no_wait: T::Boolean,
               max_wait: T.any(Integer, Float), keep: T::Boolean).void
      }
      def self.stop(targets, verbose: false, no_wait: false, max_wait: 0, keep: false)
        targets.each do |service|
          stop_service(service, no_wait:, max_wait:, keep:)
        end
      end

      sig {
        params(service: Services::FormulaWrapper, no_wait: T::Boolean, max_wait: T.any(Integer, Float),
               keep: T::Boolean).void
      }
      def self.stop_service(service, no_wait: false, max_wait: 0, keep: false)
        loaded = service.loaded?
        if !loaded && !service.pid?
          stop_unloaded_service(service, keep:)
          return
        end

        systemctl_args = no_wait ? ["--no-block"] : []
        stopped = T.let(false, T::Boolean)
        disabled_units = T.let([], T::Array[String])
        loaded_service_names = service_names_to_stop(service, loaded:)
        message = "Stopping `#{service.name}`..."
        puts no_wait ? message : "#{message} (might take a while)"

        if System.systemctl?
          stopped, disabled_units = systemd_stop(service, loaded_service_names, systemctl_args, keep:)
        elsif System.launchctl?
          loaded_service_names.each { |name| launchctl_stop(name, no_wait:, max_wait:) }
        end

        service.reset_cache!

        service_still_loaded = service_still_loaded?(service, loaded_service_names, no_wait:, stopped:)

        if !keep && !service_still_loaded
          remove_service_files(service, disabled_units:)
          # Run daemon-reload on systemctl to finish unloading stopped and deleted service.
          System::Systemctl.run(*systemctl_args, "daemon-reload") if System.systemctl?
        end

        labels = (loaded_service_names.presence || service.service_names).join(", ")
        if service_still_loaded
          opoo "Unable to stop `#{service.name}` (label: #{labels})"
          return
        end

        ohai "Successfully stopped `#{service.name}` (label: #{labels})"
      end

      sig { params(service: Services::FormulaWrapper, loaded: T::Boolean).returns(T::Array[String]) }
      private_class_method def self.service_names_to_stop(service, loaded:)
        loaded_service_names = service.loaded_service_names
        loaded_service_names = [service.active_service_name] if loaded_service_names.empty? && !loaded
        loaded_service_names
      end

      sig {
        params(
          service:              Services::FormulaWrapper,
          loaded_service_names: T::Array[String],
          no_wait:              T::Boolean,
          stopped:              T::Boolean,
        ).returns(T::Boolean)
      }
      private_class_method def self.service_still_loaded?(service, loaded_service_names, no_wait:, stopped:)
        if System.systemctl?
          !(no_wait && stopped) && (service.loaded? || service.pid?)
        else # System.launchctl?
          loaded_service_names.any? { |service_name| System.launchctl_service_running?(service_name) }
        end
      end

      sig { params(service: Services::FormulaWrapper, keep: T::Boolean).void }
      def self.stop_unloaded_service(service, keep:)
        remove_service_files(service) unless keep
        if service.service_file_present?
          sudo = System.root? ? "" : "sudo "
          odie <<~EOS
            Service `#{service.name}` is started as `#{service.owner}`. Try:
              #{sudo}#{bin} stop #{service.name}
          EOS
        elsif System.launchctl? && (stopped_name = service.service_names.find do |name|
          SystemCommand.quiet_system(System.launchctl, "bootout", "#{System.domain_target}/#{name}")
        end)
          ohai "Successfully stopped `#{service.name}` (label: #{stopped_name})"
        else
          opoo "Service `#{service.name}` is not started."
        end
      end
      private_class_method :stop_unloaded_service

      sig {
        params(service: Services::FormulaWrapper, names: T::Array[String], args: T::Array[String], keep: T::Boolean)
          .returns([T::Boolean, T::Array[String]])
      }
      private_class_method def self.systemd_stop(service, names, args, keep:)
        action = keep ? ["stop"] : ["disable", "--now"]
        disabled_units = T.let([], T::Array[String])
        results = names.flat_map do |name|
          units = service.timed? ? ["#{name}.timer", name] : [name]
          units.map do |unit|
            stopped = System::Systemctl.quiet_run(*args, *action, unit)
            if stopped && !keep
              unit = "#{name}.service" if unit == name
              disabled_units << unit
            end
            stopped
          end
        end
        [results.present? && results.all?, disabled_units]
      end

      sig { params(service_name: String, no_wait: T::Boolean, max_wait: T.any(Integer, Float)).void }
      private_class_method def self.launchctl_stop(service_name, no_wait:, max_wait:)
        launchctl = System.launchctl
        raise "launchctl is unavailable" if launchctl.nil?

        dont_wait_statuses = [
          Errno::ESRCH::Errno,
          System::LAUNCHCTL_DOMAIN_ACTION_NOT_SUPPORTED,
        ]
        System.candidate_domain_targets.each do |domain_target|
          break unless System.launchctl_service_running?(service_name)

          if no_wait
            SystemCommand.quiet_system launchctl, "bootout", "#{domain_target}/#{service_name}"
          else
            time_slept = 0
            sleep_time = 1
            loop do
              exit_status = SystemCommand.run(
                launchctl,
                args:         ["bootout", "#{domain_target}/#{service_name}"],
                print_stderr: false,
                debug:        false,
                verbose:      false,
              ).exit_status
              break if dont_wait_statuses.include?(exit_status)
              break if exit_status != Errno::EINPROGRESS::Errno &&
                       !System.launchctl_service_running?(service_name)
              break if !max_wait.zero? && time_slept >= max_wait

              sleep(sleep_time)
              time_slept += sleep_time
            end
          end
          SystemCommand.quiet_system launchctl, "stop", service_name if
            System.launchctl_service_running?(service_name)
        end
      end
    end
  end
end
