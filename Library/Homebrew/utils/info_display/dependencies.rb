# typed: strict
# frozen_string_literal: true

module Utils
  module InfoDisplay
    sig {
      params(
        requirements:     T::Array[Requirement],
        omit_macos_linux: T::Boolean,
        mark_uninstalled: T::Boolean,
        bold:             T.nilable(T::Boolean),
      ).returns(T.nilable(String))
    }
    def self.requirements_section(requirements, omit_macos_linux: false, mark_uninstalled: true, bold: nil)
      return if requirements.empty?

      lines = %w[build required recommended optional].filter_map do |type|
        reqs = requirements.select { |requirement| requirement.public_send(:"#{type}?") }
        next if reqs.empty?

        formatted = reqs.map do |requirement|
          text = requirement.display_s
          text = text.delete_suffix(" (or Linux)") if omit_macos_linux && requirement.is_a?(MacOSRequirement)
          pretty_install_status(text, installed: requirement.satisfied?, mark_uninstalled:, bold:)
        end
        "#{type.capitalize}: #{formatted.join(", ")}"
      end
      section("Requirements", lines)
    end

    sig { params(binaries: T::Array[String], additional_text: T.nilable(String)).returns(String) }
    def self.binaries_section(binaries, additional_text: nil)
      formatted = [
        (Formatter.columns(binaries.sort.uniq) if binaries.present?),
        additional_text,
      ].compact.join("\n")
      section("Binaries", formatted.empty? ? [] : [formatted])
    end

    sig { params(installed_count: Integer, total_count: Integer, mark_uninstalled: T::Boolean).returns(String) }
    def self.dependency_status_counts(installed_count, total_count, mark_uninstalled: true)
      missing_count = total_count - installed_count
      return "all installed #{Formatter.success("✔")}" if missing_count.zero?

      missing_status = mark_uninstalled ? "missing #{Formatter.error("✘")}" : "not installed"
      "#{installed_count} installed #{Formatter.success("✔")}, " \
        "#{missing_count} #{missing_status}"
    end

    sig { params(installed_count: Integer, total_count: Integer, mark_uninstalled: T::Boolean).returns(String) }
    def self.recursive_runtime_line(installed_count, total_count, mark_uninstalled: true)
      status_counts = dependency_status_counts(installed_count, total_count, mark_uninstalled:)
      "Recursive Runtime (#{total_count}): #{status_counts}"
    end

    sig {
      params(cask: Cask::Cask, formula_dependencies: T::Set[String], cask_dependencies: T::Set[String],
             visited_casks: T::Set[String]).void
    }
    def self.collect_cask_dependency_names(cask, formula_dependencies, cask_dependencies, visited_casks)
      cask.depends_on.formula.each do |name|
        dep_name = name.to_s
        formula_dependencies << dep_name
        rack = HOMEBREW_CELLAR/Utils.name_from_full_name(dep_name)
        next unless rack.directory?

        keg = Keg.from_rack(rack)
        next unless keg

        tab_deps = Tab.for_keg(keg).runtime_dependencies
        tab_deps&.each do |runtime_dep|
          dep_full_name = T.cast(runtime_dep, T::Hash[String, T.untyped])["full_name"]
          formula_dependencies << dep_full_name if dep_full_name
        end
      end

      cask.depends_on.cask.each do |name|
        token = name.to_s
        next if visited_casks.include?(token)

        cask_dependencies << token
        visited_casks << token
        begin
          dependency = Cask::CaskLoader.load(token)
          collect_cask_dependency_names(dependency, formula_dependencies, cask_dependencies, visited_casks)
        rescue Cask::CaskUnavailableError
          next
        end
      end
    end
  end
end
