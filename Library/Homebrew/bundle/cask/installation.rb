# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Cask
      class << self
        sig {
          override
            .params(name: String, no_upgrade: T::Boolean, verbose: T::Boolean, options: Homebrew::Bundle::EntryOption)
            .returns(T::Boolean)
        }
        def preinstall!(name, no_upgrade: false, verbose: false, **options)
          return true if cask_tap_changed?(name, options)

          if cask_installed?(name) && !upgrading?(no_upgrade, name, options)
            return true if pin_needed?(name, options)

            puts "Skipping install of #{name} cask. It is already installed." if verbose
            return false
          end

          true
        end

        sig {
          override.params(name: String, preinstall: T::Boolean, no_upgrade: T::Boolean, verbose: T::Boolean,
                          force: T::Boolean, options: Homebrew::Bundle::EntryOption).returns(T::Boolean)
        }
        def install!(name, preinstall: true, no_upgrade: false, verbose: false, force: false, **options)
          return true unless preinstall

          full_name = T.cast(options.fetch(:full_name, name), String)

          # Only fully-qualified names map to a tap, so unqualified tokens
          # cannot be meaningfully trusted.
          Homebrew::Trust.trust!(:cask, full_name) if options[:trusted] && Utils.full_name?(full_name)

          tap_changed = cask_tap_changed?(name, options)
          if tap_changed && casks.any? { |cask| cask.to_s == name && cask.pinned? }
            onoe "#{name} is pinned. Run `brew unpin --cask #{name}` before changing taps."
            return false
          end

          pin_only = !tap_changed && cask_installed?(name) && !upgrading?(no_upgrade, name, options)
          install_result = if pin_only
            true
          elsif !tap_changed && cask_installed?(name)
            update_status = options[:greedy] ? "may not be" : "not"
            status = "#{update_status} up-to-date"
            puts "Upgrading #{name} cask. It is installed but #{status}." if verbose
            Bundle.brew("upgrade", "--cask", full_name, verbose:)
          else
            cask_args = options.fetch(:args, {})
            args = (cask_args.is_a?(Hash) ? cask_args : {}).filter_map do |k, v|
              case v
              when TrueClass
                "--#{k}"
              when FalseClass, NilClass
                nil
              else
                "--#{k}=#{v}"
              end
            end

            args << "--force" if force
            args << "--adopt" unless args.include?("--force")
            args.uniq!

            with_args = " with #{args.join(" ")}" if args.present?
            if verbose
              action = tap_changed ? "Reinstalling" : "Installing"
              puts "#{action} #{full_name} cask#{with_args}."
            end

            installed = Bundle.brew(tap_changed ? "reinstall" : "install", "--cask", full_name, *args, verbose:)
            installed_casks << name if installed
            installed
          end
          result = install_result

          if cask_installed?(name)
            pin_result = pin_change_state!(name:, full_name:, options:, verbose:)
            result &&= pin_result

            unless pin_only
              postinstall_result = postinstall_change_state!(name:, options:, verbose:)
              result &&= postinstall_result
            end
          end

          if tap_changed && install_result
            ::Cask::Tab.clear_cache
            reset!
          end

          result
        end

        private

        sig { params(no_upgrade: T::Boolean, name: String, options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
        def upgrading?(no_upgrade, name, options)
          return false if no_upgrade || options[:pin] == true
          return true if cask_upgradable?(name)
          return false unless options[:greedy]

          cask_is_outdated_using_greedy?(name)
        end

        sig {
          params(name: String, full_name: String, options: Homebrew::Bundle::EntryOptions,
                 verbose: T::Boolean).returns(T::Boolean)
        }
        def pin_change_state!(name:, full_name:, options:, verbose:)
          return true unless pin_needed?(name, options)

          puts "Pinning #{name} cask." if verbose
          Bundle.brew("pin", "--cask", full_name, verbose:)
        end

        sig { params(name: String, options: Homebrew::Bundle::EntryOptions, verbose: T::Boolean).returns(T::Boolean) }
        def postinstall_change_state!(name:, options:, verbose:)
          postinstall = T.cast(options.fetch(:postinstall, nil), T.nilable(String))
          return true if postinstall.blank?

          puts "Running postinstall for #{name}: #{postinstall}" if verbose
          Kernel.system(postinstall) || false
        end
      end
    end
  end
end
