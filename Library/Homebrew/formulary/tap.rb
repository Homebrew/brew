# typed: strict
# frozen_string_literal: true

module Formulary
  # @api private
  # Load a registered tap source file for auditing or CI.
  sig { params(path: T.any(Pathname, String)).returns(Formula) }
  def self.from_tap_path(path)
    tap_path = Utils::Path.tap_package_path(Pathname(path), :formula)
    raise FormulaUnavailableError, path.to_s unless tap_path

    from_path(tap_path)
  end

  sig {
    params(tapped_name: String, warn: T::Boolean, migrated_from: T::Array[String])
      .returns(T.nilable([String, Tap, T.nilable(Symbol), T.nilable(String)]))
  }
  def self.tap_formula_name_type(tapped_name, warn:, migrated_from: [])
    return unless (tap_with_name = Tap.with_formula_name(tapped_name))

    tap, name = tap_with_name

    type = nil
    alias_name = nil

    # FIXME: Remove the need to do this here.
    alias_table_key = tap.core_tap? ? name : "#{tap}/#{name}"

    if (possible_alias = tap.alias_table[alias_table_key].presence)
      alias_name = name
      # FIXME: Remove the need to split the name and instead make
      #        the alias table only contain short names.
      name = Utils.name_from_full_name(possible_alias)
      type = :alias
    elsif (new_name = tap.formula_renames[name].presence)
      old_name = tap.core_tap? ? name : tapped_name
      name = new_name
      new_name = tap.core_tap? ? name : "#{tap}/#{name}"
      type = :rename
    elsif (new_tap_name = tap.tap_migrations[name].presence)
      new_tap, new_name = tap.migration_destination(name, new_tap_name)
      new_tapped_name = "#{new_tap}/#{new_name}"

      if tapped_name != new_tapped_name
        return if migrated_from.include?(new_tapped_name)

        old_name = tap.core_tap? ? name : tapped_name
        name_tap_type = tap_formula_name_type(
          new_tapped_name, warn: false, migrated_from: [*migrated_from, tapped_name]
        )
        return unless name_tap_type

        name, tap, = name_tap_type

        new_name = new_tap.core_tap? ? name : "#{tap}/#{name}"
        type = :migration
      end
    end

    warn_about_rename(tap, name, new_name, old_name, warn:)

    [name, tap, type, alias_name]
  end

  sig {
    params(tap: Tap, name: String, new_name: T.nilable(T.any(String, FalseClass)), old_name: T.nilable(String),
           warn: T::Boolean)
      .void
  }
  private_class_method def self.warn_about_rename(tap, name, new_name, old_name, warn:)
    return if !warn || !old_name || !new_name || !formula_in_tap?(name, tap)

    opoo "Formula #{old_name} was renamed to #{new_name}."
  end

  # Whether the tap provides the formula, either from the API or as a file.
  sig { params(name: String, tap: Tap).returns(T::Boolean) }
  def self.formula_in_tap?(name, tap)
    (tap.core_tap? && !Homebrew::EnvConfig.no_install_from_api? && Homebrew::API.formula_name?(name)) ||
      find_formula_in_tap(name, tap).exist?
  end

  sig { params(name: String).returns(Pathname) }
  def self.core_path(name)
    find_formula_in_tap(name.to_s.downcase, CoreTap.instance)
  end

  sig { params(name: String, tap: Tap).returns(Pathname) }
  def self.find_formula_in_tap(name, tap)
    filename = if name.end_with?(".rb")
      name
    else
      "#{name}.rb"
    end

    # For API-known formulae the sharded path can be computed directly,
    # avoiding building a map of ~8500 `Pathname`s for a single lookup.
    # Only use already-loaded API data to avoid triggering downloads here.
    if tap.is_a?(CoreTap) && !Homebrew::EnvConfig.no_install_from_api? &&
       Homebrew::API::Internal.formula_hashes_cached? && Homebrew::API.formula_name?(name)
      return tap.formula_dir/tap.new_formula_subdirectory(name)/"#{name.downcase}.rb"
    end

    tap.formula_files_by_name.fetch(name, tap.formula_dir/filename)
  end
end
