# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Bundle
      class ExecSubcommand
        sig {
          params(
            args:         String,
            global:       T::Boolean,
            file:         T.nilable(String),
            subcommand:   String,
            services:     T::Boolean,
            check:        T::Boolean,
            no_secrets:   T::Boolean,
            sandbox_path: T.nilable(String),
            deny_network: T::Boolean,
          ).void
        }
        def self.run_external_command(
          *args,
          global: false,
          file: nil,
          subcommand: "",
          services: false,
          check: false,
          no_secrets: false,
          sandbox_path: nil,
          deny_network: false
        )
          if check
            require "bundle/subcommand/check"
            CheckSubcommand.new(Homebrew::Cmd::Bundle.parser.args, context: SubcommandContext.new(
              subcommand:   "check",
              global:,
              file:,
              no_upgrade:   false,
              verbose:      false,
              force:        false,
              ask:          false,
              zap:          false,
              no_type_args: true,
              extensions:   Homebrew::Bundle.extensions,
            ), quiet: true).run
          end

          # Store the old environment so we can check if things were already set
          # before we start mutating it.
          old_env = ENV.to_h
          ENV.clear_sensitive_environment! if no_secrets

          # Setup Homebrew's ENV extensions
          ENV.activate_extensions!

          command = args.first
          raise UsageError, "No command to execute was specified!" if command.blank?
          raise UsageError, "`--sandbox` requires a writable path." if sandbox_path == ""
          raise UsageError, "`--deny-network` requires `--sandbox`." if deny_network && sandbox_path.blank?

          require "bundle/brewfile"
          @dsl ||= T.let(nil, T.nilable(Homebrew::Bundle::Dsl))
          @dsl = Homebrew::Bundle::Brewfile.read(global:, file:)

          require "formula"
          require "formulary"

          ENV.deps = @dsl.entries.filter_map do |entry|
            next if entry.type != :brew

            Formulary.factory(entry.name)
          end

          # Allow setting all dependencies to be keg-only
          # (i.e. should be explicitly in HOMEBREW_*PATHs ahead of HOMEBREW_PREFIX)
          ENV.keg_only_deps = if ENV["HOMEBREW_BUNDLE_EXEC_ALL_KEG_ONLY_DEPS"].present?
            ENV.delete("HOMEBREW_BUNDLE_EXEC_ALL_KEG_ONLY_DEPS")
            ENV.deps
          else
            ENV.deps.select(&:keg_only?)
          end
          ENV.setup_build_environment

          # Enable compiler flag filtering
          ENV.refurbish_args

          # Add variable to detect being inside a `brew bundle exec` environment
          ENV["HOMEBREW_INSIDE_BUNDLE"] = "1"

          sanitise_paths!(command)

          if subcommand == "env"
            ENV.sort.each do |key, value|
              # Skip exporting Homebrew internal variables that won't be used by other tools.
              # Those Homebrew needs have already been set to global constants and/or are exported again later.
              # Setting these globally can interfere with nested Homebrew invocations/environments.
              if key.start_with?("HOMEBREW_", "PORTABLE_RUBY_")
                ENV.delete(key)
                next
              end

              # No need to export empty values.
              next if value.blank?

              # Skip exporting things that were the same in the old environment.
              old_value = old_env[key]
              next if old_value == value

              # Look for PATH-like environment variables
              if key.include?("PATH") && value.match?(PATH_LIKE_ENV_REGEX)
                old_values = old_value.to_s.split(File::PATH_SEPARATOR)
                path = PATH.new(value)
                           .reject do |path_value|
                  # Exclude existing/old values as they've already been exported.
                  old_values.include?(path_value)
                end
                next if path.blank?

                puts "export #{key}=\"#{Utils::Shell.sh_quote(path.to_s)}:${#{key}:-}\""
              else
                puts "export #{key}=\"#{Utils::Shell.sh_quote(value)}\""
              end
            end
            return
          elsif subcommand == "sh"
            preferred_path = Utils::Shell.preferred_path(default: "/bin/bash")
            notice = "This shell uses Homebrew's build environment."
            ENV["HOMEBREW_FORCE_API_AUTO_UPDATE"] = nil
            args = [Utils::Shell.shell_with_prompt("brew bundle", preferred_path:, notice:)]
          end

          require "sandbox" if sandbox_path

          if services
            require "bundle/brew_services"

            exit_code = T.let(0, Integer)
            run_services(@dsl.entries) do
              if sandbox_path
                begin
                  Sandbox.run_command(*args, writable_path: sandbox_path, deny_network:)
                rescue ErrorDuringExecution => e
                  exit_code = e.exitstatus || 1
                end
              else
                Kernel.system(*args)
                if (system_exit_code = $CHILD_STATUS&.exitstatus)
                  exit_code = system_exit_code
                end
              end
            end
            exit!(exit_code)
          elsif sandbox_path
            Sandbox.run_command(*args, writable_path: sandbox_path, deny_network:)
          else
            exec(*args)
          end
        end
      end
    end
  end
end
