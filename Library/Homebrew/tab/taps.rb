# typed: strict
# frozen_string_literal: true

class AbstractTab
  sig { params(formula: Formula, declared_deps: T::Array[String]).returns(T::Hash[String, T.untyped]) }
  def self.formula_to_dep_hash(formula, declared_deps)
    {
      "full_name"             => formula.full_name,
      "version"               => formula.version.to_s,
      "revision"              => formula.revision,
      "bottle_rebuild"        => formula.bottle_for_tag(Utils::Bottles.tag)&.rebuild,
      "pkg_version"           => formula.pkg_version.to_s,
      "declared_directly"     => declared_deps.include?(formula.full_name),
      "compatibility_version" => formula.compatibility_version,
    }.compact
  end
  private_class_method :formula_to_dep_hash

  sig { returns(T.nilable(Tap)) }
  def tap
    tap_name = source["tap"]
    Tap.fetch(tap_name) if tap_name
  end

  # The receipt's qualified name if it belongs to a different package, accounting for tap migrations.
  sig { params(package: T.any(Formula, Cask::Cask), installed_name: String).returns(T.nilable(String)) }
  def other_tap_name(package, installed_name)
    installed_tap = tap
    return if !installed_tap || !package.tap || installed_tap == package.tap

    qualified_name = "#{installed_tap}/#{installed_name}"
    resolved = case package
    when Formula
      # If the receipt's tap (e.g. untapped or deprecated) no longer provides the formula,
      # the keg belongs to homebrew/core's formula or, without one, to any formula of that name.
      owner = provided_formula(qualified_name)
      # Avoid tapping homebrew/core just to look there.
      if !owner && (!Homebrew::EnvConfig.no_install_from_api? || CoreTap.instance.installed?)
        owner = provided_formula("#{CoreTap.instance}/#{installed_name}")
      end
      return unless owner

      owner
    when Cask::Cask then Cask::CaskLoader.tap_cask_token_type(qualified_name, warn: false)
    end
    qualified_name if resolved&.first(2) != [Utils.name_or_token(package), package.tap]
  rescue Tap::InvalidNameError
    nil
  end

  sig { params(tap: T.nilable(T.any(Tap, String))).void }
  def tap=(tap)
    tap_name = tap.is_a?(Tap) ? tap.name : tap
    source["tap"] = tap_name
  end

  private

  # The current name and tap of a formula, if that tap provides it.
  sig { params(qualified_name: String).returns(T.nilable([String, Tap])) }
  def provided_formula(qualified_name)
    name_tap_type = Formulary.tap_formula_name_type(qualified_name, warn: false)
    return unless name_tap_type

    name, tap, = name_tap_type
    [name, tap] if Formulary.formula_in_tap?(name, tap)
  end
end
