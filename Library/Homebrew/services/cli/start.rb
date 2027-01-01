# typed: strict
# frozen_string_literal: true

module Homebrew
  module Services
    module Cli
      # Start a service.
      sig {
        params(
          targets:      T::Array[Services::FormulaWrapper],
          service_file: T.nilable(String),
          verbose:      T::Boolean,
        ).void
      }
      def self.start(targets, service_file = nil, verbose: false)
        file = T.let(nil, T.nilable(Pathname))

        if service_file.present?
          file = Pathname.new service_file
          raise UsageError, "Service file #{file} does not exist." unless file.exist?
        end

        targets.each do |service|
          next if report_service_running_or_loaded?(service, running_status: "started")

          odie "Formula `#{service.name}` is not installed." unless service.installed?

          # A file found in one keg must not be installed for the next target.
          target_file = file || keg_service_file(service)

          install_service_file(service, target_file)

          if !target_file && verbose
            ohai "Generated service file for #{service.formula.name}:"
            unit_contents = service.dest.read.gsub("\n", "\n   ")
            puts "   #{unit_contents}"
            puts
          end

          # Never skip loading when ownership was taken, otherwise
          # only skip a `--sudo-service-user` service when not root.
          root_ownership_taken = take_root_ownership?(service)
          next if !root_ownership_taken && sudo_service_user && !System.root?

          service_load(service, nil, enable: true)
        end
      end

      sig { params(service: Services::FormulaWrapper).returns(T.nilable(Pathname)) }
      private_class_method def self.keg_service_file(service)
        if service.source_service_file.exist? || System.systemctl?
          nil
        elsif service.formula.opt_prefix.exist? &&
              (keg = Keg.for service.formula.opt_prefix) &&
              keg.plist_installed?
          service_file = Dir["#{keg}/*#{service.service_file.extname}"].first
          Pathname.new service_file if service_file.present?
        end
      end

      sig {
        params(
          service: Services::FormulaWrapper,
          file:    T.nilable(T.any(String, Pathname)),
          enable:  T::Boolean,
        ).returns(String)
      }
      def self.launchctl_load(service, file:, enable:)
        service_name = FormulaWrapper.service_file_label(file) || service.service_name
        if enable
          SystemCommand.safe_system System.launchctl, "enable",
                                    "#{System.domain_target}/#{service_name}"
        end
        SystemCommand.safe_system System.launchctl, "bootstrap", System.domain_target, file
        service_name
      end

      sig { params(service: Services::FormulaWrapper, enable: T::Boolean).void }
      def self.systemd_load(service, enable:)
        System::Systemctl.run("start", service.service_name)
        if service.timed?
          System::Systemctl.run("start", service.timer_name)
          System::Systemctl.run("enable", service.timer_name) if enable
        elsif enable
          System::Systemctl.run("enable", service.service_name)
        end
      end

      sig { params(service: Services::FormulaWrapper, file: T.nilable(Pathname), enable: T::Boolean).void }
      def self.service_load(service, file, enable:)
        check_service_user(service, enable:)

        loaded_service_name = service.service_name
        if System.launchctl?
          service.path_dirs.each(&:mkpath)
          if file.nil? && !enable && service.service_file_generated? &&
             (contents = service.service_contents) != service.source_service_file.read
            Tempfile.create([service.service_name, ".plist"]) do |tempfile|
              tempfile.write(contents)
              tempfile.flush
              loaded_service_name = launchctl_load(service, file: Pathname(tempfile.path), enable:)
            end
          else
            file ||= enable ? service.dest : service.source_service_file
            loaded_service_name = launchctl_load(service, file:, enable:)
          end
        elsif System.systemctl?
          # Systemctl loads based upon location so only install service
          # file when it is not installed. Used with the `run` command.
          install_service_file(service, file) unless service.dest.exist?
          service.path_dirs.each(&:mkpath)
          systemd_load(service, enable:)
        end

        function = enable ? "started" : "ran"
        ohai("Successfully #{function} `#{service.name}` (label: #{loaded_service_name})")
      end

      sig { params(service: Services::FormulaWrapper, enable: T::Boolean).void }
      private_class_method def self.check_service_user(service, enable:)
        if System.root? && !service.service_startup? && !sudo_service_user
          opoo <<~EOS
            `#{service.name}` must be run as non-root to start at user login.
            The service will run as root unless configured otherwise.
          EOS
        elsif !System.root? && service.service_startup?
          opoo "`#{service.name}` must be run as root to start at system startup."
        end

        if (service_user = sudo_service_user) && !System.user_exists?(service_user)
          function = enable ? "start" : "run"
          odie "Cannot #{function} `#{service.name}` as `#{service_user}` is not a user!"
        end
      end
    end
  end
end
