# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    module Installer
      # Options that do not change the `brew install` command line, so entries carrying
      # only these can share one invocation.
      BATCHABLE_OPTION_KEYS = [:full_name, :trusted].freeze

      sig {
        params(
          entry:          InstallableEntry,
          entries:        T::Array[InstallableEntry],
          installed_taps: T::Array[String],
          formula_names:  T::Set[String],
        ).returns(T::Boolean)
      }
      def self.homebrew_batchable?(entry, entries:, installed_taps:, formula_names:)
        return false unless batchable_options?(entry)
        return false if tap_dependencies(entry, entries:, installed_taps:).present?

        package = if entry.cls == Brew
          require "formula"
          formula = Formula[entry.full_name]
          return false if batch_conflicts?(formula, entries, formula_names)

          formula
        else
          require "cask/cask_loader"
          ::Cask::CaskLoader.load(entry.full_name)
        end
        return false unless (tap = package.tap)

        entry.install_name = ::Utils.fully_qualified_name(package)
        return true if tap.core_tap? || tap.core_cask_tap?

        if entry.cls == Brew
          tap.cask_tokens.exclude?(entry.install_name)
        else
          tap.formula_names.exclude?(entry.install_name) && tap.aliases.exclude?(entry.install_name)
        end
      rescue
        false
      end
      private_class_method :homebrew_batchable?

      sig {
        params(formula: Formula, entries: T::Array[InstallableEntry], formula_names: T::Set[String])
          .returns(T::Boolean)
      }
      private_class_method def self.batch_conflicts?(formula, entries, formula_names)
        conflicts = formula.conflicts.map(&:name)
        return false if conflicts.empty?
        return true if conflicts.any? { |name| Brew.formula_installed?(name) }

        formula_names.merge(formula_names_with_dependencies(entries)) if formula_names.empty?
        conflicts.any? { |name| formula_names.include?(Formula[name].full_name) }
      end

      sig { params(entry: InstallableEntry).returns(T::Boolean) }
      private_class_method def self.batchable_options?(entry)
        case entry.cls.name
        when "Homebrew::Bundle::Brew"
          return false if (entry.options.keys - BATCHABLE_OPTION_KEYS).any?
          return false if Brew.formula_tap_changed?(entry.full_name)
        when "Homebrew::Bundle::Cask"
          return false if (entry.options.keys - [*BATCHABLE_OPTION_KEYS, :args]).any?

          args = entry.options.fetch(:args, {})
          return false if T.cast(args, Homebrew::Bundle::NestedEntryOptions).present?
          return false if Cask.cask_tap_changed?(entry.name, entry.options)
        else
          return false
        end

        true
      end

      # Returns the requested formula names, including optional formula and cask dependencies.
      sig { params(entries: T::Array[InstallableEntry]).returns(T::Set[String]) }
      def self.formula_names_with_dependencies(entries)
        require "formula"

        formula_names = Brew.formula_names_with_dependencies(
          entries.filter_map { |entry| Formula[entry.full_name] if entry.cls == Brew },
        )
        formula_names += Cask.formula_dependencies(
          entries.filter_map { |entry| entry.full_name if entry.cls == Cask }, recursive: true
        )
        formula_names.to_set
      end

      sig {
        params(
          entry:      InstallableEntry,
          no_upgrade: T::Boolean,
          verbose:    T::Boolean,
          force:      T::Boolean,
          quiet:      T::Boolean,
        ).returns(T::Boolean)
      }
      def self.install_entry!(entry, no_upgrade:, verbose:, force:, quiet:)
        name = entry.name
        options = entry.options
        verb = entry.verb
        cls = entry.cls

        preinstall = if cls.preinstall!(name, **options, no_upgrade:, verbose:)
          puts Formatter.success("#{verb} #{name}")
          true
        else
          puts "Using #{name}" unless quiet
          false
        end

        if cls.install!(name, **options,
                        preinstall:, no_upgrade:, verbose:, force:)
          true
        else
          $stderr.puts Formatter.error("#{verb} #{name} failed.")
          false
        end
      rescue => e
        report_install_error(entry.name, e)
        false
      end
      private_class_method :install_entry!
    end
  end
end
