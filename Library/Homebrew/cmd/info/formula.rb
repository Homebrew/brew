# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      sig { params(formula: Formula, shadowed_by: T.nilable(Tap)).void }
      def info_formula(formula, shadowed_by: nil)
        verbose = args.verbose?
        installed_formula, shadowed_tap = installed_resolution(formula)
        shadowing_formula = installed_formula if shadowed_tap && installed_formula.is_a?(Formula)
        kegs = formula.installed_kegs(from_tap: true)
        installed = kegs.any?
        outdated = installed && formula.outdated?

        stable = formula.stable
        stable_version = (outdated ? formula.pkg_version : stable.version).to_s if stable
        bottled = stable.present? && stable.bottled? && formula.pour_bottle?
        missing_libraries, missing_library_deps = installed ? formula.missing_library_linkage : [[], Set.new]
        installed_version = outdated_formula_version(formula, kegs, outdated:)

        kegs = ordered_kegs(kegs)
        installation_status = formula_installation_status(formula, installed:, verbose:)

        installed_conflicts, conflicts = formula_conflicts(formula)
        puts Utils::InfoDisplay.package_summary(
          formula_or_cask:     formula,
          title:               Utils::InfoDisplay::Title.new(
            shadowed:          shadowing_formula.present?,
            version:           stable_version,
            installed_version:,
            installed:,
            outdated:,
            warning:           missing_libraries.present?,
            removed:           removed_formula?(formula, kegs),
            stable:            stable.present?,
            bottled:,
            head:              formula.head.present?,
            keg_only:          formula.keg_only?,
          ),
          shadowed_by:         shadowed_by&.name,
          aliases:             formula.aliases,
          old_names:           formula.oldnames,
          conflicts:,
          installed_conflicts:,
          installation_status:,
          source_url:          github_info(formula),
          license:             formula.license,
          installed_versions:  installed_section_rows(shadowing_formula || formula, verbose:),
          verbose:,
        )

        print_formula_dependencies(formula, kegs, outdated:, missing_libraries:, missing_library_deps:)

        print_formula_requirements_and_options(formula)

        print_formula_caveats(formula, kegs, verbose:)

        return unless formula.core_formula?

        Utils::Analytics.formula_output(formula, args:)
      end

      private

      sig { params(formula: Formula, kegs: T::Array[Keg], outdated: T::Boolean).returns(T.nilable(String)) }
      def outdated_formula_version(formula, kegs, outdated:)
        return unless outdated

        (formula.linked_version || kegs.max_by(&:scheme_and_version)&.version).to_s
      end

      sig { params(formula: Formula, kegs: T::Array[Keg]).returns(T::Boolean) }
      def removed_formula?(formula, kegs)
        tap = formula.tap
        return false if kegs.empty? || !tap

        kegs.all? { |keg| keg.tab.tap == tap && keg.deleted_formula? }
      end

      sig { params(formula: Formula).void }
      def print_formula_requirements_and_options(formula)
        requirements_section = Utils::InfoDisplay.requirements_section(formula.requirements.to_a, bold: true)
        puts requirements_section if requirements_section

        return if formula.options.empty? && !formula.head

        ohai "Options"
        Options.dump_for_formula formula
      end

      sig { params(formula: Formula, kegs: T::Array[Keg], verbose: T::Boolean).void }
      def print_formula_caveats(formula, kegs, verbose:)
        caveats = Caveats.new(formula, shadowed_path: !verbose)
        if verbose
          binaries = formula_binaries(formula, kegs)
          if binaries.present?
            binaries = binaries.sort.uniq - caveats.shadowed_path_executables.map(&:first)
            puts Utils::InfoDisplay.binaries_section(binaries, additional_text: caveats.shadowed_path_text)
          end
        end

        if (caveats_string = caveats.to_s.presence)
          ohai "Caveats", caveats_string
        end
      end

      sig {
        params(formula: Formula, kegs: T::Array[Keg], outdated: T::Boolean,
               missing_libraries: T::Array[String], missing_library_deps: T::Set[String]).void
      }
      def print_formula_dependencies(formula, kegs, outdated:, missing_libraries:, missing_library_deps:)
        installed = kegs.any?
        tab_runtime_deps = kegs.last&.runtime_dependencies
        runtime_deps = if outdated
          formula.runtime_dependencies(read_from_tab: false, undeclared: false).map { { "full_name" => it.name } }
        else
          tab_runtime_deps
        end
        show_build = show_build_dependencies?(kegs, formula, installed:)
        dependency_lines = %w[build required recommended optional].filter_map do |type|
          next if type == "build" && !show_build

          deps = formula.deps.public_send(type).uniq
          next if deps.empty?

          tab_deps = tab_runtime_deps if type == "required"
          mark_uninstalled = installed && %w[build required].include?(type)
          dependency_list = decorate_dependencies(deps, tab_runtime_deps: tab_deps, mark_uninstalled:,
                                                  formula_outdated: outdated, missing_library_deps:)
          "#{type.capitalize} (#{deps.count}): #{dependency_list}"
        end
        append_missing_libraries(dependency_lines, missing_libraries)
        append_runtime_dependencies(dependency_lines, runtime_deps, outdated:)
        if $stdout.tty? && installed
          dependency_lines.concat([dependent_summary(formula, build: false),
                                   dependent_summary(formula, build: true)].compact)
        end
        puts Utils::InfoDisplay.section("Dependencies", dependency_lines) if dependency_lines.present?
      end

      sig {
        params(dependency_lines: T::Array[String], runtime_deps: T.nilable(T::Array[T::Hash[String, T.untyped]]),
               outdated: T::Boolean)
          .void
      }
      def append_runtime_dependencies(dependency_lines, runtime_deps, outdated:)
        return if runtime_deps.blank?

        installed_count = runtime_deps.count do |dep|
          name = dep["full_name"]
          name && Formula.rack_installed?(Utils.name_from_full_name(name))
        end
        dependency_lines << Utils::InfoDisplay.recursive_runtime_line(
          installed_count, runtime_deps.count, mark_uninstalled: !outdated
        )
      end

      sig { params(dependency_lines: T::Array[String], missing_libraries: T::Array[String]).void }
      def append_missing_libraries(dependency_lines, missing_libraries)
        missing_library_names = missing_libraries.map { |lib| File.basename(lib) }.uniq
        return if missing_library_names.blank?

        decorated = missing_library_names.map { |lib| pretty_uninstalled(lib, bold: false) }.join(", ")
        dependency_lines << "Missing libraries (#{missing_library_names.count}): #{decorated}"
      end

      sig { params(kegs: T::Array[Keg], formula: Formula, installed: T::Boolean).returns(T::Boolean) }
      def show_build_dependencies?(kegs, formula, installed:)
        built_from_source = kegs.any? { |keg| !keg.tab.poured_from_bottle }
        built_from_source || (!installed && Utils::InfoDisplay.formula_installs_from_source?(formula))
      end
    end
  end
end
