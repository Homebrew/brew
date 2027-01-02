# typed: strict
# frozen_string_literal: true

module Homebrew
  module Fetch
    sig {
      params(
        formula:                    Formula,
        force_bottle:               T::Boolean,
        bottle_tag:                 T.nilable(Symbol),
        build_from_source_formulae: T::Array[String],
        os:                         T.nilable(Symbol),
        arch:                       T.nilable(Symbol),
      ).returns(T::Boolean)
    }
    def fetch_bottle?(formula, force_bottle:, bottle_tag:, build_from_source_formulae:, os:, arch:)
      bottle = formula.bottle

      return true if force_bottle && bottle.present?
      if os.present?
        return true
      elsif ENV["HOMEBREW_TEST_GENERIC_OS"].present?
        # `:generic` bottles don't exist and `--os` flag is not specified.
        return false
      end
      return true if arch.present?
      return true if bottle_tag.present? && formula.bottled?(bottle_tag)

      bottle.present? &&
        formula.pour_bottle? &&
        build_from_source_formulae.exclude?(formula.full_name) &&
        bottle.compatible_locations?
    end

    private

    sig {
      params(
        requested_names: T::Array[String],
        regex:           Regexp,
        capture:         Symbol,
        named:           T.proc.params(name: String).returns(T::Boolean),
        aliases:         T::Hash[String, String],
        renames:         T::Hash[String, String],
      ).returns(T.nilable(T::Array[String]))
    }
    def api_fetch_names(requested_names, regex:, capture:, named:, aliases:, renames:)
      names = requested_names.filter_map do |requested_name|
        name = requested_name[regex, capture]
        next if name.blank?

        name = name.downcase
        name = aliases.fetch(name, name)
        name = renames.fetch(name, name)
        next unless named.call(name)

        name
      end
      return if names.length != requested_names.length

      names
    end

    sig { params(formula: Formula).returns(T.nilable(Requirement)) }
    def unsupported_os_requirement_for(formula)
      formula.requirements.find do |requirement|
        next if requirement.optional?
        next if requirement.test? && !requirement.build?

        (requirement.is_a?(MacOSRequirement) || requirement.is_a?(LinuxRequirement)) && !requirement.satisfied?
      end
    end
  end
end
