# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    module Installer
      sig {
        params(
          entries:    T::Array[InstallableEntry],
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          quiet:      T::Boolean,
        ).returns([Integer, Integer])
      }
      def self.batch_install_homebrew!(entries, no_upgrade:, verbose:, force:, quiet:)
        actionable = entries.select do |entry|
          if entry.cls.preinstall!(entry.name, **entry.options, no_upgrade:, verbose:)
            puts Formatter.success("#{entry.verb} #{entry.name}")
            true
          else
            puts "Using #{entry.name}" unless quiet
            false
          end
        end

        install_args = []
        install_args << "--adopt" if !force && actionable.any? { |entry| entry.cls == Cask }
        install_args.push("--force", "--overwrite") if force
        batch_succeeded = actionable.empty? || with_env("HOMEBREW_NO_INSTALL_UPGRADE" => nil) do
          Bundle.brew("install", *install_args, *actionable.map(&:install_name), verbose:)
        end

        # The batch changed what is installed, so the memoised views of it are stale.
        require "formula"
        Formula.clear_cache
        Brew.reset!
        Cask.reset!

        success = 0
        failure = 0
        entries.each do |entry|
          # `brew install` exits non-zero if any package failed, so a successful batch
          # means every entry in it succeeded. Only when it failed do we have to ask what
          # ended up installed, since the exit status cannot name the entry that failed.
          entry_succeeded = batch_succeeded || if entry.cls == Brew
                                                 Brew.formula_installed_and_up_to_date?(entry.name, no_upgrade:)
                                               else
                                                 Cask.cask_installed_and_up_to_date?(entry.name, no_upgrade:)
          end
          if entry_succeeded &&
             entry.cls.install!(entry.name, **entry.options, preinstall: false, no_upgrade:, verbose:, force:)
            success += 1
          else
            $stderr.puts Formatter.error("#{entry.verb} #{entry.name} failed.")
            failure += 1
          end
        end
        return [success, failure] if batch_succeeded || failure.positive?

        # `brew install` also exits non-zero when every package ends up installed,
        # e.g. after a failed `post_install`, so no entry stands out as the failure.
        names = actionable.map(&:name).join(", ")
        $stderr.puts Formatter.error("`brew install` of #{names} failed.")
        [success, 1]
      end
      private_class_method :batch_install_homebrew!

      sig {
        params(
          entries:    T::Array[InstallableEntry],
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          quiet:      T::Boolean,
        ).returns([Integer, Integer])
      }
      def self.batch_install_package_type!(entries, no_upgrade:, verbose:, force:, quiet:)
        cls = entries.fetch(0).cls
        batch_options = {}
        batch_options[:npm_packages] = entries.map(&:name) if cls == Npm
        failure = 0
        actionable = entries.select do |entry|
          if cls.preinstall!(entry.name, **entry.options, **batch_options, no_upgrade:, verbose:)
            puts Formatter.success("#{entry.verb} #{entry.name}")
            true
          else
            puts "Using #{entry.name}" unless quiet
            false
          end
        rescue => e
          report_install_error(entry.name, e)
          failure += 1
          false
        end
        return [entries.length - failure, failure] if actionable.empty?

        batch_succeeded = begin
          cls.install_batch!(actionable.map(&:entry), verbose:)
        rescue => e
          opoo "#{cls.check_label} batch installation failed: #{e}" if verbose
          false
        end
        cls.reset!
        return [entries.length - failure, failure] if batch_succeeded

        actionable.each do |entry|
          next unless cls.preinstall!(entry.name, **entry.options, **batch_options, no_upgrade:, verbose: false)
          next if cls.install!(entry.name, **entry.options, preinstall: true, no_upgrade:, verbose:, force:)

          $stderr.puts Formatter.error("#{entry.verb} #{entry.name} failed.")
          failure += 1
        rescue => e
          report_install_error(entry.name, e)
          failure += 1
        end
        [entries.length - failure, failure]
      end
      private_class_method :batch_install_package_type!
    end
  end
end
