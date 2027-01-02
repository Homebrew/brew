# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Info
      sig { params(formula: Formula).returns([T::Array[String], T::Array[String]]) }
      def formula_conflicts(formula)
        installed_conflicts = []
        conflicts = formula.conflicts.filter_map do |conflict|
          resolved = resolve_related_formula(conflict.name)
          next if resolved && resolved.full_name == formula.full_name

          conflict_name = resolved&.full_name || conflict.name
          reason = " (because #{conflict.reason})" if conflict.reason
          conflict_line = "#{conflict_name}#{reason}"
          installed_conflicts << conflict_line if resolved&.any_version_installed?
          conflict_line
        end
        [installed_conflicts.sort, conflicts.sort]
      end

      private

      sig { params(formula: Formula, verbose: T::Boolean).returns(T::Array[Utils::InfoDisplay::InstalledVersion]) }
      def installed_section_rows(formula, verbose: false)
        siblings = formula.versioned_formulae
        parent_name = formula.unversioned_formula_name
        parent = resolve_related_formula(parent_name) if parent_name
        related = [formula, parent, *siblings].compact.uniq(&:full_name)
        installed = related.to_h { |other| [other, other.installed_kegs(from_tap: true)] }
        installed.reject! { |_, kegs| kegs.empty? }
        ordered = sort_by_installed_version(installed)
        with_kegs = ordered.flat_map do |other, kegs|
          ordered_kegs(kegs, newest_first: true).each_with_index.map { |keg, index| [other, keg, index.zero?] }
        end
        with_kegs = with_kegs.select { |_other, keg, newest| newest || keg.linked? } unless verbose
        with_kegs.map do |other, keg, newest|
          outdated = other.outdated?
          name_status = pretty_install_status(other.full_name, installed: true, outdated:)
          version = keg.version.to_s
          latest = other.pkg_version.to_s
          version = "#{version} → #{latest}" if newest && outdated && latest != version
          tab_string = keg.tab.to_s
          details = ["Cellar: #{keg}"]
          details << tab_string unless tab_string.empty?
          Utils::InfoDisplay::InstalledVersion.new(
            name:    name_status,
            version:,
            size:    "(#{keg.abv})",
            linked:  keg.linked?,
            details:,
          )
        end
      end

      sig { params(installed: T::Hash[Formula, T::Array[Keg]]).returns(T::Array[[Formula, T::Array[Keg]]]) }
      def sort_by_installed_version(installed)
        installed.sort_by do |other, kegs|
          kegs.max_by(&:scheme_and_version)&.scheme_and_version || other.pkg_version
        end.reverse
      end

      sig { params(name: String).returns(T.nilable(Formula)) }
      def resolve_related_formula(name)
        Formulary.factory(name)
      rescue FormulaUnavailableError
        nil
      end

      sig {
        params(dependencies:         T::Array[Dependency],
               tab_runtime_deps:     T.nilable(T::Array[T::Hash[String, T.untyped]]),
               mark_uninstalled:     T::Boolean,
               formula_outdated:     T::Boolean,
               missing_library_deps: T::Set[String]).returns(String)
      }
      def decorate_dependencies(dependencies, tab_runtime_deps: nil, mark_uninstalled: true,
                                formula_outdated: false, missing_library_deps: Set.new)
        dependencies.map do |dep|
          display = dep_display_s(dep)
          matching_tab_dep = tab_runtime_deps&.find do |d|
            name = d["full_name"]
            name == dep.name || name&.then { Utils.name_from_full_name(it) } == dep.name
          end
          full_name = matching_tab_dep&.fetch("full_name") || dep.name
          installed = Formula.rack_installed?(full_name)
          formula = begin
            dep.to_formula
          rescue FormulaUnavailableError, TapFormulaAmbiguityError
            nil
          end
          installed ||= formula&.any_version_installed? == true
          outdated = installed && formula&.outdated? == true
          warning = missing_library_deps.include?(Utils.name_from_full_name(dep.name))
          needed_by_installed_keg = if formula_outdated && tab_runtime_deps
            matching_tab_dep.present?
          else
            mark_uninstalled
          end
          pretty_install_status(display, warning:, installed:, outdated:,
                                 mark_uninstalled: needed_by_installed_keg, bold: true)
        end.join(", ")
      end

      sig { params(dep: Dependency).returns(String) }
      def dep_display_s(dep)
        return dep.name if dep.option_tags.empty?

        options = dep.option_tags.map { |o| "--#{o}" }.join(" ")
        "#{dep.name} #{options}"
      end
    end
  end
end
