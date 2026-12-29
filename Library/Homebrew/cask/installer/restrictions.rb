# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(cask_only: T::Boolean).void }
    def forbidden_tap_check(cask_only: false)
      return if Tap.allowed_taps.blank? && Tap.forbidden_taps.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
        "\n#{contact}"
      end

      # Check the cask itself before its dependencies, since dependency resolution
      # for casks triggers a download via `primary_container`.
      cask_tap = @cask.tap
      if cask_tap.present? && (!cask_tap.allowed_by_env? || cask_tap.forbidden_by_env?)
        cask_error_message = "forbidden for installation because it has the tap #{cask_tap}\n" \
                             "but this tap "
        unless cask_tap.allowed_by_env?
          cask_error_message << "was not allowed by #{owner} in `$HOMEBREW_ALLOWED_TAPS`"
        end
        cask_error_message << " and\n" if !cask_tap.allowed_by_env? && cask_tap.forbidden_by_env?
        cask_error_message << "was forbidden by #{owner} in `$HOMEBREW_FORBIDDEN_TAPS`" if cask_tap.forbidden_by_env?
        cask_error_message << ".#{owner_contact}"

        raise CaskCannotBeInstalledError.new(@cask, cask_error_message)
      end

      return if cask_only || skip_cask_deps?

      cask_and_formula_dependencies.each do |cask_or_formula|
        dep_tap = cask_or_formula.tap
        next if dep_tap.blank? || (dep_tap.allowed_by_env? && !dep_tap.forbidden_by_env?)

        dep_full_name = cask_or_formula.full_name
        error_message = "forbidden for installation because it has a dependency #{dep_full_name}\n" \
                        "from the #{dep_tap} tap but this tap "
        error_message << "was not allowed by #{owner} in `$HOMEBREW_ALLOWED_TAPS`" unless dep_tap.allowed_by_env?
        error_message << " and\n" if !dep_tap.allowed_by_env? && dep_tap.forbidden_by_env?
        error_message << "was forbidden by #{owner} in `$HOMEBREW_FORBIDDEN_TAPS`" if dep_tap.forbidden_by_env?
        error_message << ".#{owner_contact}"

        raise CaskCannotBeInstalledError.new(@cask, error_message)
      end
    end

    sig { params(cask_only: T::Boolean).void }
    def forbidden_cask_and_formula_check(cask_only: false)
      forbid_casks = Homebrew::EnvConfig.forbid_casks?
      forbidden_formulae = Set.new(Homebrew::EnvConfig.forbidden_formulae.to_s.split)
      forbidden_casks = Set.new(Homebrew::EnvConfig.forbidden_casks.to_s.split)
      return if !forbid_casks && forbidden_formulae.blank? && forbidden_casks.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
        "\n#{contact}"
      end

      cask_variable = if forbid_casks
        "HOMEBREW_FORBID_CASKS"
      elsif forbidden_casks.include?(@cask.token) || forbidden_casks.include?(@cask.full_name)
        "HOMEBREW_FORBIDDEN_CASKS"
      end

      if cask_variable
        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation by #{owner} in `#{cask_variable}`.#{owner_contact}
        EOS
        )
      end

      return if cask_only || skip_cask_deps?

      cask_and_formula_dependencies.each do |dep_cask_or_formula|
        dep_name, dep_type, variable = if dep_cask_or_formula.is_a?(Cask) && forbidden_casks.present?
          dep_cask = dep_cask_or_formula
          env_variable = "HOMEBREW_FORBIDDEN_CASKS"
          dep_cask_name = if forbidden_casks.include?(dep_cask.token)
            dep_cask.token
          elsif forbidden_casks.include?(dep_cask.full_name)
            dep_cask.full_name
          end
          [dep_cask_name, "cask", env_variable]
        elsif dep_cask_or_formula.is_a?(Formula) && forbidden_formulae.present?
          dep_formula = dep_cask_or_formula
          formula_name = if forbidden_formulae.include?(dep_formula.name)
            dep_formula.name
          elsif dep_formula.tap.present? &&
                forbidden_formulae.include?(dep_formula.full_name)
            dep_formula.full_name
          end
          [formula_name, "formula", "HOMEBREW_FORBIDDEN_FORMULAE"]
        end
        next if dep_name.blank?

        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation because it has a dependency #{dep_name} but the
          #{dep_name} #{dep_type} was forbidden for installation by #{owner} in `#{variable}`.#{owner_contact}
        EOS
        )
      end
    end

    sig { void }
    def forbidden_cask_artifacts_check
      forbidden_artifacts = Set.new(Homebrew::EnvConfig.forbidden_cask_artifacts.to_s.split)
      return if forbidden_artifacts.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      owner_contact = if (contact = Homebrew::EnvConfig.forbidden_owner_contact.presence)
        "\n#{contact}"
      end

      artifacts.each do |artifact|
        artifact_type = artifact.class.name.to_s.split("::").last&.downcase
        next if artifact_type.nil?

        next unless forbidden_artifacts.include?(artifact_type)

        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation because it contains a '#{artifact_type}' artifact, which is forbidden for installation by #{owner} in `HOMEBREW_FORBIDDEN_CASK_ARTIFACTS`.#{owner_contact}
        EOS
        )
      end
    end
  end
end
