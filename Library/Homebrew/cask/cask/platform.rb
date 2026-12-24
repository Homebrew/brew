# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    sig { returns(T::Boolean) }
    def font?
      artifacts.all?(Artifact::Font)
    end

    sig { returns(T::Boolean) }
    def installable_artifact?
      artifacts.any? do |artifact|
        artifact.respond_to?(:install_phase) || artifact.is_a?(Artifact::StageOnly)
      end
    end

    sig { returns(T::Boolean) }
    def supports_linux? = !depends_on.requires_macos?

    sig { returns(T::Boolean) }
    def supports_macos?
      !depends_on.requires_linux?
    end

    # True if this cask can be installed on this platform.
    sig { returns(T::Boolean) }
    def valid_platform?
      if Homebrew::SimulateSystem.simulating_or_running_on_macos?
        supports_macos?
      else
        supports_linux?
      end
    end

    # True if this cask doesn't support this platform.
    # Casks loaded from the internal API use the value stored there for this platform.
    sig { returns(T::Boolean) }
    def incompatible?
      return api_source&.[]("incompatible") == true if loaded_from_internal_api?

      !platform_supported?(Homebrew::SimulateSystem.current_tag)
    end

    sig { returns(T::Boolean) }
    def uninstall_flight_blocks?
      artifacts.any? do |artifact|
        case artifact
        when Artifact::PreflightBlock
          artifact.directives.key?(:uninstall_preflight)
        when Artifact::PostflightBlock
          artifact.directives.key?(:uninstall_postflight)
        end
      end
    end

    sig { params(bottle_tag: ::Utils::Bottles::Tag, installable: T::Boolean).returns(T::Boolean) }
    def platform_supported?(bottle_tag, installable: true)
      return false if version.blank? || sha256.blank? || url.blank?
      return false if installable && !installable_artifact?

      meets_platform_requirements?(bottle_tag)
    end

    # Whether the cask's OS, macOS version and architecture requirements allow this platform.
    sig { params(bottle_tag: ::Utils::Bottles::Tag).returns(T::Boolean) }
    def meets_platform_requirements?(bottle_tag)
      if bottle_tag.linux?
        return false unless supports_linux?
      else
        return false unless supports_macos?
      end

      arch_supported = depends_on.arch&.any? do |arch|
        required_arch = ::Utils::Bottles::Tag.new(system: bottle_tag.system, arch: arch[:type]).standardized_arch
        required_arch == bottle_tag.standardized_arch
      end
      return false if arch_supported == false

      return true unless bottle_tag.macos?

      [depends_on.macos, depends_on.maximum_macos].compact.all? do |requirement|
        requirement.allows?(bottle_tag.to_macos_version)
      end
    end
  end
end
