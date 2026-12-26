# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { void }
    def check_requirements
      check_stanza_os_requirements
      check_supported_system
      check_macos_requirements
      check_arch_requirements

      return if (artifact = @cask.artifacts.find(&:requires_sudo?)).nil? || SystemCommand.sudo_available?

      raise CaskError, "#{@cask}: The #{artifact.class.dsl_key} artifact requires sudo, " \
                       "but sudo is unavailable or HOMEBREW_NO_SUDO is set."
    end

    sig { void }
    def check_stanza_os_requirements
      return if @cask.supports_macos?

      raise CaskError, "#{@cask}: This cask requires Linux."
    end

    sig { void }
    def check_supported_system
      # API data without an installable artifact means this system is unsupported.
      # Source loads keep working for unaudited casks, e.g. naked containers.
      return unless @cask.loaded_from_api?
      return if @cask.installable_artifact?

      os_name = Homebrew::SimulateSystem.simulating_or_running_on_macos? ? "macOS" : "Linux"
      raise CaskError, "#{@cask}: This cask is not available on #{os_name}."
    end

    sig { void }
    def check_macos_requirements
      macos_requirement = [@cask.depends_on.macos, @cask.depends_on.maximum_macos].compact.find { !it.satisfied? }
      return unless macos_requirement

      raise CaskError, "#{@cask}: #{macos_requirement.message(type: :cask)}"
    end

    sig { void }
    def check_arch_requirements
      return if (arches = @cask.depends_on.arch).nil?

      @current_arch = T.let(@current_arch, T.nilable(T::Hash[Symbol, T.nilable(T.any(Symbol, Integer))]))
      @current_arch ||= { type: Hardware::CPU.type, bits: Hardware::CPU.bits }
      return if arches.any? do |arch|
        arch[:type] == @current_arch[:type] &&
        Array(arch[:bits]).include?(@current_arch[:bits])
      end

      architectures = arches.join(", ")
      raise CaskError,
            "#{@cask}: This cask depends on hardware architecture being one of " \
            "[#{architectures}], but you are running #{@current_arch}."
    end

    sig { returns(T::Array[T.any(Formula, ::Cask::Cask)]) }
    def cask_and_formula_dependencies
      return @cask_and_formula_dependencies if @cask_and_formula_dependencies

      graph = ::Utils::TopologicalHash.graph_package_dependencies(@cask)

      raise CaskSelfReferencingDependencyError, @cask.token if graph.fetch(@cask).include?(@cask)

      pc = primary_container
      raise "unexpected nil primary_container" unless pc

      ::Utils::TopologicalHash.graph_package_dependencies(pc.dependencies, graph)

      @cask_and_formula_dependencies = graph.tsort_with_cycles do |cycles|
        cyclic_dependencies = cycles.sort_by(&:count).fetch(-1) - [@cask]
        raise CaskCyclicDependencyError.new(@cask.token, ::Utils::Text.to_sentence(cyclic_dependencies))
      end - [@cask]
    end

    sig { returns(T::Array[T.any(Formula, ::Cask::Cask)]) }
    def missing_cask_and_formula_dependencies
      cask_and_formula_dependencies.reject do |cask_or_formula|
        case cask_or_formula
        when Formula
          cask_or_formula.any_version_installed? && cask_or_formula.optlinked?
        when Cask
          cask_or_formula.installed?
        end
      end
    end

    sig { void }
    def enqueue_dependency_downloads
      return if download_failed? || !@top_level

      cask_installers, formula_installers = dependency_installers(defer_fetch: true)
      if cask_installers.any?
        Homebrew::Install.enqueue_cask_installers(cask_installers)
      end
      if formula_installers.any?
        @dependency_formula_installers = Homebrew::Install.enqueue_formulae(formula_installers,
                                                                            download_queue: @download_queue)
      end
      @dependencies_enqueued = true
    end
  end
end
