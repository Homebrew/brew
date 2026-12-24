# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      sig { params(no_upgrade: T::Boolean, verbose: T::Boolean).returns(T::Boolean) }
      def preinstall!(no_upgrade: false, verbose: false)
        return true if self.class.formula_tap_changed?(@full_name)

        if installed? && (self.class.no_upgrade_with_args?(no_upgrade, @name) || @pin ||
                          !self.class.formula_upgradable?(@full_name))
          return true if pin_needed?

          puts "Skipping install of #{@name} formula. It is already installed." if verbose
          @changed = nil
          return false
        end

        true
      end

      sig { params(preinstall: T::Boolean, no_upgrade: T::Boolean, verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def install!(preinstall: true, no_upgrade: false, verbose: false, force: false)
        if preinstall && installed? && self.class.formula_tap_changed?(@full_name) &&
           self.class.formula_pinned?(@full_name)
          self.class.onoe "#{@name} is pinned. Run `brew unpin --formula #{@name}` before changing taps."
          return false
        end

        # An installed pinned entry only needs its pin unless its requested tap changed.
        install_result = if preinstall && (!@pin || !installed? || self.class.formula_tap_changed?(@full_name))
          install_change_state!(no_upgrade:, verbose:, force:)
        else
          true
        end
        result = install_result

        if installed?
          service_result = service_change_state!(verbose:)
          result &&= service_result

          link_result = link_change_state!(verbose:)
          result &&= link_result

          pin_result = pin_change_state!(verbose:)
          result &&= pin_result

          postinstall_result = postinstall_change_state!(verbose:)
          result &&= postinstall_result

          if result && @version_file.present?
            # Use the version from the environment if it hasn't changed.
            # Strip the revision number because it's not part of the non-Homebrew version.
            version = if !changed? && (env_version = Bundle.formula_versions_from_env(@name))
              PkgVersion.parse(env_version).version
            else
              self.class.installed_formula(@full_name).version
            end.to_s
            File.write(@version_file, "#{version}\n")

            puts "Wrote #{@name} version #{version} to #{@version_file}" if verbose
          end
        end

        result
      end

      sig { params(no_upgrade: T::Boolean, verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def install_change_state!(no_upgrade:, verbose:, force:)
        require "tap"

        # Trust before tapping: installing the tap loads the formula, which
        # triggers the trust check before any later step could grant trust.
        # Only fully-qualified names map to a tap, so unqualified names cannot
        # be meaningfully trusted.
        Homebrew::Trust.trust!(:formula, @full_name) if @trusted && Utils.full_name?(@full_name)

        if (tap_with_name = ::Tap.with_formula_name(@full_name))
          tap, = tap_with_name
          tap.ensure_installed!
        end

        return false unless resolve_conflicts!(verbose:)

        if installed? && self.class.formula_tap_changed?(@full_name)
          reinstall_args = @args.dup
          reinstall_args << "--force" if force
          @changed = Bundle.brew("reinstall", "--formula", @full_name, *reinstall_args, verbose:)
          return false unless @changed

          Tab.clear_cache
          Formula.clear_cache
          self.class.reset!
          true
        elsif installed?
          upgrade_formula!(verbose:, force:)
        else
          install_formula!(verbose:, force:)
        end
      end

      private

      sig { params(verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def install_formula!(verbose:, force:)
        install_args = @args.dup
        install_args << "--force" << "--overwrite" if force
        install_args << "--skip-link" if @link == false
        with_args = " with #{install_args.join(" ")}" if install_args.present?
        puts "Installing #{@name} formula#{with_args}. It is not currently installed." if verbose
        unless Bundle.brew("install", "--formula", @full_name, *install_args, verbose:)
          @changed = nil
          return false
        end

        self.class.installed_formulae << @name
        @changed = true
        true
      end

      sig { params(verbose: T::Boolean, force: T::Boolean).returns(T::Boolean) }
      def upgrade_formula!(verbose:, force:)
        upgrade_args = []
        upgrade_args << "--force" if force
        with_args = " with #{upgrade_args.join(" ")}" if upgrade_args.present?
        puts "Upgrading #{@name} formula#{with_args}. It is installed but not up-to-date." if verbose
        unless Bundle.brew("upgrade", "--formula", @full_name, *upgrade_args, verbose:)
          @changed = nil
          return false
        end

        @changed = true
        true
      end
    end
  end
end
