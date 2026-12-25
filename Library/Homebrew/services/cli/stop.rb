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
        running = !loaded && service.pid?
        if !loaded && !running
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
          return
        end

        systemctl_args = no_wait ? ["--no-block"] : []
        systemctl_stop_results = T.let([], T::Array[T::Boolean])
        disabled_units = T.let([], T::Array[String])
        loaded_service_names = service.loaded_service_names
        loaded_service_names = [service.active_service_name] if loaded_service_names.empty? && running
        message = "Stopping `#{service.name}`..."
        puts no_wait ? message : "#{message} (might take a while)"

        if System.systemctl?
          loaded_service_names.each do |service_name|
            unit_names = [service_name]
            unit_names.unshift("#{service_name}.timer") if service.timed?
            unit_names.each do |unit_name|
              result = System::Systemctl.quiet_run(*systemctl_args, *(keep ? ["stop"] : ["disable", "--now"]),
                                                   unit_name)
              systemctl_stop_results << result
              next if keep || !result

              unit_name = "#{service_name}.service" if unit_name == service_name
              disabled_units << unit_name
            end
          end
        elsif System.launchctl?
          launchctl = System.launchctl
          raise "launchctl is unavailable" if launchctl.nil?

          dont_wait_statuses = [
            Errno::ESRCH::Errno,
            System::LAUNCHCTL_DOMAIN_ACTION_NOT_SUPPORTED,
          ]
          loaded_service_names.each do |service_name|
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

        service.reset_cache!

        service_still_loaded = if System.systemctl?
          if no_wait && systemctl_stop_results.present? && systemctl_stop_results.all?
            false
          else
            service.loaded? || service.pid?
          end
        else # System.launchctl?
          loaded_service_names.any? { |service_name| System.launchctl_service_running?(service_name) }
        end

        if !keep && !service_still_loaded
          remove_service_files(service, disabled_units:)
          # Run daemon-reload on systemctl to finish unloading stopped and deleted service.
          System::Systemctl.run(*systemctl_args, "daemon-reload") if System.systemctl?
        end

        labels = loaded_service_names.presence || service.service_names
        if service_still_loaded
          opoo "Unable to stop `#{service.name}` (label: #{labels.join(", ")})"
        else
          ohai "Successfully stopped `#{service.name}` (label: #{labels.join(", ")})"
        end
      end
    end
  end
end
