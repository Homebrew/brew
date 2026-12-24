# typed: strict
# frozen_string_literal: true

module Cask
  class Info
    sig { params(cask: Cask, mark_uninstalled: T::Boolean).returns(T.nilable(String)) }
    def self.deps_info(cask, mark_uninstalled: true)
      depends_on = cask.depends_on

      formula_deps = depends_on.formula.map do |dep|
        name = dep.to_s
        decorate_dependency(
          name,
          installed:        Formula.rack_installed?(name),
          mark_uninstalled:,
        )
      end

      cask_deps = depends_on.cask.map do |dep|
        name = dep.to_s
        decorate_dependency(
          "#{name} (cask)",
          installed:        (Caskroom.path/name).directory?,
          mark_uninstalled:,
        )
      end

      all_deps = formula_deps + cask_deps
      return if all_deps.empty?

      formula_dependencies = T.let(Set.new, T::Set[String])
      cask_dependencies = T.let(Set.new, T::Set[String])
      ::Utils::InfoDisplay.collect_cask_dependency_names(cask, formula_dependencies, cask_dependencies,
                                                         Set[cask.token])
      recursive_count = formula_dependencies.count + cask_dependencies.count
      lines = ["Required (#{all_deps.count}): #{all_deps.join(", ")}"]
      unless recursive_count.zero?
        installed_count = formula_dependencies.count do |name|
          Formula.rack_installed?(name)
        end + cask_dependencies.count do |name|
          (Caskroom.path/name).directory?
        end
        lines << ::Utils::InfoDisplay.recursive_runtime_line(installed_count, recursive_count)
      end

      "#{::Utils::InfoDisplay.section("Dependencies", lines)}\n"
    end

    sig { params(dep: String, installed: T::Boolean, mark_uninstalled: T::Boolean).returns(String) }
    def self.decorate_dependency(dep, installed:, mark_uninstalled: true)
      pretty_install_status(dep, installed:, mark_uninstalled:)
    end

    sig { params(cask: Cask).returns(T.nilable(String)) }
    def self.language_info(cask)
      return if cask.languages.empty?

      <<~EOS
        #{ohai_title("Languages")}
        #{cask.languages.join(", ")}
      EOS
    end

    sig { params(cask: Cask).returns(T.nilable(String)) }
    def self.repo_url(cask)
      return unless (tap = cask.tap)

      if tap.custom_remote? && !tap.remote.nil?
        tap.remote
      else
        "#{tap.default_remote}/blob/HEAD/#{tap.relative_cask_path(cask.token)}"
      end
    end

    sig { params(cask: Cask).returns(T.nilable(String)) }
    def self.artifact_info(cask)
      groups = T.let({}, T::Hash[String, T::Array[String]])
      cask.artifacts.each do |artifact|
        next unless artifact.respond_to?(:install_phase)
        next unless DSL::ORDINARY_ARTIFACT_CLASSES.include?(artifact.class)
        next if artifact.is_a?(Artifact::Binary)

        heading, detail = case artifact
        when Artifact::App, Artifact::AppImage
          ["Apps", artifact.summarize]
        when Artifact::Font
          ["Fonts", artifact.summarize]
        when Artifact::Manpage
          ["Manpages", artifact.summarize]
        when Artifact::AudioUnitPlugin, Artifact::Colorpicker, Artifact::InternetPlugin, Artifact::Qlplugin,
             Artifact::VstPlugin, Artifact::Vst3Plugin
          ["Plugins", artifact.to_s]
        else
          ["Artifacts", artifact.to_s]
        end
        (groups[heading] ||= []) << detail
      end
      return if groups.empty?

      %w[Apps Fonts Manpages Plugins Artifacts].filter_map do |heading|
        next unless (artifacts = groups[heading])

        [ohai_title(heading), *artifacts].join("\n")
      end.join("\n")
    end
  end
end
