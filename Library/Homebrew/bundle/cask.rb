# typed: strict
# frozen_string_literal: true

require "utils"
require "utils/output"
require "bundle/package_type"
require "trust"

module Homebrew
  module Bundle
    class Cask < Homebrew::Bundle::PackageType
      extend ::Utils::Output::Mixin

      sig { override.returns(Symbol) }
      def self.type = :cask

      sig { override.returns(String) }
      def self.check_label = "Cask"

      sig { override.void }
      def self.reset!
        @casks = T.let(nil, T.nilable(T::Array[::Cask::Cask]))
        @cask_names = T.let(nil, T.nilable(T::Array[String]))
        @cask_oldnames = T.let(nil, T.nilable(T::Hash[String, String]))
        @installed_casks = T.let(nil, T.nilable(T::Array[String]))
        @outdated_casks = T.let(nil, T.nilable(T::Array[String]))
      end

      sig { returns(T::Array[::Cask::Cask]) }
      def self.casks
        return [] unless Bundle.cask_installed?

        require "cask/caskroom"
        @casks ||= T.let(::Cask::Caskroom.casks, T.nilable(T::Array[::Cask::Cask]))
      end

      # Override makes `name` a required argument unlike the parent's default-argument signature.
      # rubocop:disable Sorbet/AllowIncompatibleOverride
      sig {
        override(allow_incompatible: true).params(name: String, options: Homebrew::Bundle::EntryOptions).returns(String)
      }
      # rubocop:enable Sorbet/AllowIncompatibleOverride
      def self.install_verb(name, options = {})
        return "Reinstalling" if cask_tap_changed?(name, options)
        return "Pinning" if pin_needed?(name, options)
        return "Installing" if !cask_installed?(name) || !upgrading?(false, name, options)

        "Upgrading"
      end

      sig { override.params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
      def format_checkable(entries)
        checkable_entries(entries).map { |entry| entry.options.fetch(:full_name, entry.name).to_s.downcase }
      end

      sig { override.params(cask: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
      def installed_and_up_to_date?(cask, no_upgrade: false)
        raise "cask must be a String, got #{cask.class}: #{cask}" unless cask.is_a?(String)

        self.class.cask_installed_and_up_to_date?(cask, no_upgrade:)
      end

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

          installed_from_tap = !tap_changed && cask_installed?(name)
          pin_only = installed_from_tap && !upgrading?(no_upgrade, name, options)
          install_result = pin_only || install_cask(name, full_name, options, installed_from_tap:,
                                                    tap_changed:, force:, verbose:)
          result = install_result

          if cask_installed?(name)
            result = [
              install_result,
              pin_change_state!(name:, full_name:, options:, verbose:),
              pin_only || postinstall_change_state!(name:, options:, verbose:),
            ].all?
          end

          if tap_changed && install_result
            ::Cask::Tab.clear_cache
            reset!
          end

          result
        end

        private

        sig {
          params(name: String, full_name: String, options: Homebrew::Bundle::EntryOptions,
                 installed_from_tap: T::Boolean, tap_changed: T::Boolean, force: T::Boolean, verbose: T::Boolean)
            .returns(T::Boolean)
        }
        def install_cask(name, full_name, options, installed_from_tap:, tap_changed:, force:, verbose:)
          if installed_from_tap
            update_status = options[:greedy] ? "may not be" : "not"
            puts "Upgrading #{name} cask. It is installed but #{update_status} up-to-date." if verbose
            return Bundle.brew("upgrade", "--cask", full_name, verbose:)
          end

          args = cask_install_args(options, force:)
          command = tap_changed ? "reinstall" : "install"
          with_args = " with #{args.join(" ")}" if args.present?
          puts "#{command.capitalize}ing #{full_name} cask#{with_args}." if verbose

          installed = Bundle.brew(command, "--cask", full_name, *args, verbose:)
          installed_casks << name if installed
          installed
        end

        sig { params(options: Homebrew::Bundle::EntryOptions, force: T::Boolean).returns(T::Array[String]) }
        def cask_install_args(options, force:)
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
          args.uniq
        end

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

      sig {
        params(name: String, no_upgrade: T::Boolean, options: Homebrew::Bundle::EntryOption).returns(T::Boolean)
      }
      def self.installable_or_upgradable?(name, no_upgrade: false, **options)
        !cask_installed?(name) || upgrading?(no_upgrade, name, options)
      end

      sig { params(cask: String, no_upgrade: T::Boolean).returns(T::Boolean) }
      def self.cask_installed_and_up_to_date?(cask, no_upgrade: false)
        return false if cask_tap_changed?(cask)
        return false unless cask_installed?(cask)
        return true if no_upgrade

        !cask_upgradable?(cask)
      end

      sig { params(name: String, options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.cask_tap_changed?(name, options = {})
        full_name = options.fetch(:full_name, name)
        return false unless full_name.is_a?(String)
        return false unless Utils.full_name?(full_name)

        require "cask/cask_loader"
        return false unless (token_tap_type = ::Cask::CaskLoader.tap_cask_token_type(full_name, warn: false))

        token, tap, = token_tap_type
        casks.any? { |cask| cask.to_s == token && cask.tap != tap }
      end

      sig { params(cask: String, array: T::Array[String]).returns(T::Boolean) }
      def self.cask_in_array?(cask, array)
        return true if array.include?(cask)

        array.include?(Utils.name_from_full_name(cask))
      end

      sig { params(cask: String).returns(T::Boolean) }
      def self.cask_installed?(cask)
        return true if cask_in_array?(cask, installed_casks)

        old_name = cask_oldnames[cask]
        old_name ||= cask_oldnames[Utils.name_from_full_name(cask)]
        return false unless old_name
        return false unless cask_in_array?(old_name, installed_casks)

        opoo "#{cask} was renamed to #{old_name}"

        true
      end

      sig { params(cask: String).returns(T::Boolean) }
      def self.cask_upgradable?(cask)
        cask_in_array?(cask, outdated_casks)
      end

      sig { params(name: String, options: Homebrew::Bundle::EntryOptions).returns(T::Boolean) }
      def self.pin_needed?(name, options)
        return false if options[:pin] != true || !cask_installed?(name)

        casks.none? { |cask| cask.to_s == name && cask.pinned? }
      end

      sig { returns(T::Array[String]) }
      def self.installed_casks
        @installed_casks ||= cask_names
      end

      sig { returns(T::Array[String]) }
      def self.outdated_casks
        @outdated_casks ||= outdated_cask_names
      end

      sig { returns(T::Array[String]) }
      def self.cask_names
        @cask_names ||= casks.map(&:to_s)
      end

      sig { returns(T::Array[String]) }
      def self.outdated_cask_names
        return [] unless Bundle.cask_installed?

        casks.reject(&:pinned?)
             .select { |c| c.outdated?(greedy: false) }
             .map(&:to_s)
      end

      sig { params(cask_name: String).returns(T::Boolean) }
      def self.cask_is_outdated_using_greedy?(cask_name)
        return false unless Bundle.cask_installed?

        cask = casks.find { |installed_cask| installed_cask.to_s == cask_name }
        return false if cask.nil? || cask.pinned?

        cask.outdated?(greedy: true)
      end

      class << self
        sig { override.params(describe: T::Boolean, casks: T::Array[::Cask::Cask]).returns(String) }
        def dump(describe: false, casks: self.casks)
          trusted_casks = Homebrew::Trust.trusted_entries(:cask)
          casks.map do |cask|
            description = "# #{cask.desc}\n" if describe && cask.desc.present?
            config = ", args: { #{explicit_s(cask.config)} }" if cask.config.present? && cask.config.explicit.present?
            caskline = "#{description}cask \"#{cask.full_name}\"#{config}"
            caskline += ", pin: true" if cask.pinned?
            caskline += ", trusted: true" if trusted_casks.include?(cask.full_name)
            caskline
          end.join("\n")
        end

        sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
        def dump_output(describe: false, no_restart: false)
          _ = no_restart

          dump(describe:)
        end

        sig { returns(T::Hash[String, String]) }
        def cask_oldnames
          @cask_oldnames ||= casks.each_with_object({}) do |c, hash|
            oldnames = c.old_tokens
            next if oldnames.blank?

            oldnames.each do |oldname|
              hash[oldname] = c.full_name
              if (tap_name = Utils.tap_from_full_name(c.full_name))
                hash["#{tap_name}/#{oldname}"] = c.full_name
              end
            end
          end
        end

        # Cleanup keeps direct formula and unpack dependencies, preferring installed casks.
        # Recursive queries include all declared formula dependencies from current cask
        # definitions and raise if a cask is unavailable.
        sig { params(cask_list: T::Array[String], recursive: T::Boolean).returns(T::Array[String]) }
        def formula_dependencies(cask_list, recursive: false)
          return [] if cask_list.blank?

          require "cask/cask_loader"

          installed = recursive ? [] : casks
          resolved = cask_list.filter_map do |name|
            installed.find { |cask| name == cask.to_s || name == cask.full_name } || ::Cask::CaskLoader.load(name)
          rescue ::Cask::CaskUnavailableError
            raise if recursive
          end
          unless recursive
            require "installed_dependents"
            return InstalledDependents.cask_formula_dependencies(resolved)
          end

          require "bundle/brew"
          require "formula"
          require "utils/topological_hash"

          resolved.flat_map do |cask|
            Brew.formula_names_with_dependencies(
              ::Utils::TopologicalHash.graph_package_dependencies(cask).keys.grep(Formula),
            )
          end
        end

        # Return installed tokens for the requested casks and their recursive dependencies,
        # keeping unresolved references as given.
        sig { params(cask_list: T::Array[String]).returns(T::Array[String]) }
        def casks_with_dependencies(cask_list)
          return [] if cask_list.empty?

          require "cask/caskroom"

          installed = ::Cask::Caskroom.casks_by_name(casks)
          tokens = T.let(Set.new, T::Set[String])
          queue = cask_list.dup
          while (ref = queue.shift)
            cask = installed[ref.downcase]
            next unless tokens.add?(cask&.token || ref)

            queue.concat(cask.depends_on.cask) if cask
          end
          tokens.to_a
        end

        private

        sig { params(cask_config: ::Cask::Config).returns(String) }
        def explicit_s(cask_config)
          cask_config.explicit.map do |key, value|
            # inverse of #env - converts :languages config key back to --language flag
            if key == :languages
              key = "language"
              value = Array(cask_config.explicit.fetch(:languages, [])).join(",")
            end
            display_value = value.to_s.sub(/^#{Dir.home}/, "~")
            "#{key}: \"#{display_value}\""
          end.join(", ")
        end
      end
    end
  end
end
