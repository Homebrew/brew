# typed: strict
# frozen_string_literal: true

module Cask
  class Installer
    sig { params(cask_only: T::Boolean).void }
    def forbidden_tap_check(cask_only: false)
      return if Tap.allowed_taps.blank? && Tap.forbidden_taps.blank?

      # Check the cask itself before its dependencies, since dependency resolution
      # for casks triggers a download via `primary_container`.
      cask_tap = @cask.tap
      if (reason = cask_tap&.installation_restriction)
        message = "forbidden for installation because it has the tap #{cask_tap}\nbut this tap #{reason}"
        raise CaskCannotBeInstalledError.new(@cask, message)
      end

      return if cask_only || skip_cask_deps?

      cask_and_formula_dependencies.each do |cask_or_formula|
        dep_tap = cask_or_formula.tap
        next unless (dep_reason = dep_tap&.installation_restriction)

        dep_message = "forbidden for installation because it has a dependency #{cask_or_formula.full_name}\n" \
                      "from the #{dep_tap} tap but this tap #{dep_reason}"
        raise CaskCannotBeInstalledError.new(@cask, dep_message)
      end
    end

    sig { params(cask_only: T::Boolean).void }
    def forbidden_cask_and_formula_check(cask_only: false)
      forbid_casks = Homebrew::EnvConfig.forbid_casks?
      forbidden_formulae = Set.new(Homebrew::EnvConfig.forbidden_formulae.to_s.split)
      forbidden_casks = Set.new(Homebrew::EnvConfig.forbidden_casks.to_s.split)
      return if !forbid_casks && forbidden_formulae.blank? && forbidden_casks.blank?

      owner = Homebrew::EnvConfig.forbidden_owner
      cask_variable = if forbid_casks
        "HOMEBREW_FORBID_CASKS"
      elsif forbidden_cask_name(@cask, forbidden_casks)
        "HOMEBREW_FORBIDDEN_CASKS"
      end

      if cask_variable
        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation by #{owner} in `#{cask_variable}`.#{forbidden_owner_contact}
        EOS
        )
      end

      return if cask_only || skip_cask_deps?

      cask_and_formula_dependencies.each do |dependency|
        dep_name, dep_type, variable = case dependency
        when Cask
          name = forbidden_cask_name(dependency, forbidden_casks)
          [name, "cask", "HOMEBREW_FORBIDDEN_CASKS"]
        when Formula
          next if forbidden_formulae.empty?

          name = forbidden_formula_name(dependency, forbidden_formulae)
          [name, "formula", "HOMEBREW_FORBIDDEN_FORMULAE"]
        end
        next if dep_name.blank?

        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation because it has a dependency #{dep_name} but the
          #{dep_name} #{dep_type} was forbidden for installation by #{owner} in `#{variable}`.#{forbidden_owner_contact}
        EOS
        )
      end
    end

    sig { void }
    def forbidden_cask_artifacts_check
      forbidden_artifacts = Set.new(Homebrew::EnvConfig.forbidden_cask_artifacts.to_s.split)
      return if forbidden_artifacts.blank?

      owner = Homebrew::EnvConfig.forbidden_owner

      artifacts.each do |artifact|
        artifact_type = artifact.class.name.to_s.split("::").last&.downcase
        next if artifact_type.nil?

        next unless forbidden_artifacts.include?(artifact_type)

        raise CaskCannotBeInstalledError.new(@cask, <<~EOS
          forbidden for installation because it contains a '#{artifact_type}' artifact, which is forbidden for installation by #{owner} in `HOMEBREW_FORBIDDEN_CASK_ARTIFACTS`.#{forbidden_owner_contact}
        EOS
        )
      end
    end

    private

    sig { params(dependency: Formula, forbidden_formulae: T::Set[String]).returns(T.nilable(String)) }
    def forbidden_formula_name(dependency, forbidden_formulae)
      if forbidden_formulae.include?(dependency.name)
        dependency.name
      elsif dependency.tap.present? && forbidden_formulae.include?(dependency.full_name)
        dependency.full_name
      end
    end

    sig { params(cask: Cask, forbidden_casks: T::Set[String]).returns(T.nilable(String)) }
    def forbidden_cask_name(cask, forbidden_casks)
      return if forbidden_casks.empty?
      return cask.token if forbidden_casks.include?(cask.token)

      cask.full_name if forbidden_casks.include?(cask.full_name)
    end

    sig { returns(T.nilable(String)) }
    def forbidden_owner_contact
      contact = Homebrew::EnvConfig.forbidden_owner_contact.presence
      "\n#{contact}" if contact
    end
  end
end
