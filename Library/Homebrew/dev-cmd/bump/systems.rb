# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Bump
      sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Array[[T.nilable(Symbol), Symbol, Symbol]]) }
      def version_systems(formula_or_cask)
        # When blocks are absent, arch is not relevant. For consistency, we
        # simulate the arm architecture.
        if !formula_or_cask.is_a?(Cask::Cask) || !formula_or_cask.on_system_blocks_exist?
          return [[nil, :arm, :general]]
        end

        arch_options = OnSystem::ARCH_OPTIONS

        # If the cask restricts to specific architectures via
        # `depends_on arch:`, only simulate those architectures.
        arch_deps = formula_or_cask.depends_on.arch
        if arch_deps.present?
          supported_archs = arch_deps.filter_map { |dep| dep[:type] } & arch_options
          arch_options = supported_archs if supported_archs.present?
        end

        # Only resolve every platform for casks that already resolve to one version per operating system.
        # Casks with a shared version resolve versions by architecture only.
        system_options = arch_options.map { |arch| [nil, arch, arch] }
        if formula_or_cask.on_os_blocks_exist?
          current_os = Homebrew::SimulateSystem.current_os
          macos = if MacOSVersion::SYMBOLS.include?(current_os)
            current_os
          else
            MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
          end
          systems = { macos:, linux: :linux }
          detected_versions = {}
          loaded_cask = formula_or_cask.refresh_copy
          detected_system_options = platform_version_options(systems, detected_versions, loaded_cask)
          macos_versions = detected_versions.values_at(:arm, :intel).compact.uniq
          linux_versions = detected_versions.values_at(:linux_arm, :linux_intel).compact.uniq
          if macos_versions.one? && linux_versions.one? && macos_versions != linux_versions
            system_options = detected_system_options
          end
        end

        system_options
      end

      private

      sig {
        params(systems: T::Hash[Symbol, Symbol], detected_versions: T::Hash[Symbol, Version],
               loaded_cask: Cask::Cask)
          .returns(T::Array[[Symbol, Symbol, Symbol]])
      }
      def platform_version_options(systems, detected_versions, loaded_cask)
        BumpVersionParser::VERSION_PLATFORMS.filter_map do |version_type, (system, arch)|
          os = systems.fetch(system)
          tag = Utils::Bottles::Tag.new(system: os, arch:)
          loaded_cask.refresh_for_tag(tag) do
            next if tag.macos? && !loaded_cask.supports_macos?
            next if tag.linux? && !loaded_cask.supports_linux?

            supported_archs = loaded_cask.depends_on.arch.to_a.filter_map { |dep| dep[:type] }
            next if supported_archs.present? && supported_archs.exclude?(arch)
            next unless (loaded_version = loaded_cask.version)

            detected_versions[version_type] = Version.new(loaded_version)
            [os, arch, version_type]
          end
        end
      end
    end
  end
end
