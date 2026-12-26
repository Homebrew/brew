# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      sig { params(formula: Formula, shadowed_by: T.nilable(Tap)).void }
      def info_formula(formula, shadowed_by: nil)
        args = self.args
        verbose = args.verbose?
        tap = formula.tap
        installed_formula, shadowed_tap = installed_resolution(formula)
        shadowing_formula = installed_formula if shadowed_tap && installed_formula.is_a?(Formula)
        kegs = formula.installed_kegs(from_tap: true)
        installed = kegs.any?
        outdated = installed && formula.outdated?

        stable = formula.stable
        stable_version = (outdated ? formula.pkg_version : stable.version).to_s if stable
        bottled = stable.present? && stable.bottled? && formula.pour_bottle?
        missing_libraries, missing_library_deps = if installed
          formula.missing_library_linkage
        else
          [[], Set.new]
        end
        installed_version = if outdated
          (formula.linked_version || kegs.max_by(&:scheme_and_version)&.version).to_s
        end

        heads, versioned = kegs.partition { |keg| keg.version.head? }
        kegs = [
          *heads.sort_by { |keg| -keg.tab.time.to_i },
          *versioned.sort_by(&:scheme_and_version),
        ]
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
            removed:           installed && tap.present? &&
                                 kegs.all? { |keg| keg.tab.tap == tap && keg.deleted_formula? },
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

        tab_runtime_deps = kegs.last&.runtime_dependencies
        runtime_deps = if outdated
          formula.runtime_dependencies(read_from_tab: false, undeclared: false).map { { "full_name" => it.name } }
        else
          tab_runtime_deps
        end
        built_from_source = kegs.any? { |keg| !keg.tab.poured_from_bottle }
        installs_from_source = !installed && Utils::InfoDisplay.formula_installs_from_source?(formula)
        dependency_lines = %w[build required recommended optional].filter_map do |type|
          next if type == "build" && !built_from_source && !installs_from_source

          deps = formula.deps.public_send(type).uniq
          next if deps.empty?

          optional_type = ["recommended", "optional"].include?(type)
          tab_deps = tab_runtime_deps if installed && type == "required"
          mark_uninstalled = installed && !optional_type
          dependency_list = decorate_dependencies(deps, tab_runtime_deps: tab_deps, mark_uninstalled:,
                                                  formula_outdated: outdated, missing_library_deps:)
          "#{type.capitalize} (#{deps.count}): #{dependency_list}"
        end
        missing_library_names = missing_libraries.map { |lib| File.basename(lib) }.uniq
        if missing_library_names.present?
          decorated = missing_library_names.map { |lib| pretty_uninstalled(lib, bold: false) }.join(", ")
          dependency_lines << "Missing libraries (#{missing_library_names.count}): #{decorated}"
        end
        if runtime_deps.present?
          installed_count = runtime_deps.count do |dep|
            dep_name = dep["full_name"]&.then { Utils.name_from_full_name(it) }
            next false unless dep_name

            Formula.rack_installed?(dep_name)
          end
          dependency_lines << Utils::InfoDisplay.recursive_runtime_line(
            installed_count, runtime_deps.count, mark_uninstalled: !outdated
          )
        end
        if $stdout.tty? && kegs.any?
          { "Dependents" => false, "Build dependents" => true }.each do |type, build|
            names = self.class.installed_dependent_names(formula.possible_names, build:)
            next if names.empty?

            dependency_lines << if verbose
              "#{type} (#{names.count}): #{names.join(", ")}"
            else
              "#{type}: #{names.count}"
            end
          end
        end
        puts Utils::InfoDisplay.section("Dependencies", dependency_lines) if dependency_lines.present?

        requirements_section = Utils::InfoDisplay.requirements_section(formula.requirements.to_a, bold: true)
        puts requirements_section if requirements_section

        if !formula.options.empty? || formula.head
          ohai "Options"
          Options.dump_for_formula formula
        end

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

        return unless formula.core_formula?

        Utils::Analytics.formula_output(formula, args:)
      end
    end
  end
end
