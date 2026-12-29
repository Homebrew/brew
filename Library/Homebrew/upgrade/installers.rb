# typed: strict
# frozen_string_literal: true

module Homebrew
  module Upgrade
    sig {
      params(
        formulae_to_install: T::Array[Formula], flags: T::Array[String], dry_run: T::Boolean,
        force_bottle: T::Boolean, build_from_source_formulae: T::Array[String],
        dependents: T::Boolean, interactive: T::Boolean, keep_tmp: T::Boolean,
        debug_symbols: T::Boolean, force: T::Boolean, overwrite: T::Boolean,
        debug: T::Boolean, quiet: T::Boolean, verbose: T::Boolean
      ).returns(T::Array[FormulaInstaller])
    }
    def self.formula_installers(
      formulae_to_install,
      flags:,
      dry_run: false,
      force_bottle: false,
      build_from_source_formulae: [],
      dependents: false,
      interactive: false,
      keep_tmp: false,
      debug_symbols: false,
      force: false,
      overwrite: false,
      debug: false,
      quiet: false,
      verbose: false
    )
      return [] if formulae_to_install.empty?

      # Sort keg-only before non-keg-only formulae to avoid any needless conflicts
      # with outdated, non-keg-only versions of formulae being upgraded.
      formulae_to_install.replace(formulae_to_install.partition(&:keg_only?).flatten(1))

      dependency_graph = Utils::TopologicalHash.graph_package_dependencies(formulae_to_install)
      sorted = dependency_graph.tsort_with_cycles do |cycles|
        raise CyclicDependencyError, cycles if Homebrew::EnvConfig.developer?

        cycle_names = cycles.map { |cycle| Utils::Text.to_sentence(cycle) }.join(", ")
        odebug "Ignoring cyclic dependencies: #{cycle_names}"
      end
      formulae_to_install = sorted & formulae_to_install

      # We need to fetch the bottle tabs ahead of the `Install.fetch_formulae`
      # pipeline because we need to first filter out those formulae with all
      # runtime dependencies already satisfied (see below).
      download_queue = Homebrew::DownloadQueue.new
      begin
        installers = formulae_to_install.filter_map do |formula|
          Migrator.migrate_if_needed(formula, force:, dry_run:)
          begin
            fi = create_formula_installer(
              formula,
              flags:,
              download_queue:,
              force_bottle:,
              build_from_source_formulae:,
              interactive:,
              keep_tmp:,
              debug_symbols:,
              force:,
              overwrite:,
              debug:,
              quiet:,
              verbose:,
            )
            fi.fetch_bottle_tab(quiet: !debug, enqueue: true)
            fi
          rescue CannotInstallFormulaError => e
            ofail e
            nil
          rescue UnsatisfiedRequirements, DownloadError => e
            ofail "#{formula}: #{e}"
            nil
          end
        end

        download_queue.fetch(only: Resource::BottleManifest, heading: "Downloading bottle manifests",
                             allow_failures: true)
      ensure
        download_queue.shutdown
      end

      installers = installers.filter_map do |fi|
        # The upgrade plan has already reported these.
        next if FormulaInstaller.blocked_by_pinned_dependencies.include?(fi.formula)

        fi.determine_bottle_tab_attributes

        if dry_run
          begin
            fi.check_install_sanity
          rescue CannotInstallFormulaError => e
            ofail e.message
            next
          end
        end

        fi
      end
      return installers if dry_run || !dependents

      filter_dependent_formula_installers(installers)
    end

    sig { params(formula_installers: T::Array[FormulaInstaller]).returns(T::Array[FormulaInstaller]) }
    def self.filter_dependent_formula_installers(formula_installers)
      formula_installers.reject do |fi|
        all_runtime_deps_installed = fi.bottle_tab_runtime_dependencies.presence&.all? do |dependency, hash|
          minimum_version = if (version = hash["version"])
            Version.new(version)
          end
          Dependency.new(dependency).installed?(minimum_version:, minimum_revision: hash["revision"].to_i)
        end

        next false unless all_runtime_deps_installed

        ohai "Not upgrading #{fi.formula.full_specified_name}: " \
             "installed runtime dependencies satisfy bottle metadata"
        true
      end
    end
  end
end
