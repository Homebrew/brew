# typed: strict
# frozen_string_literal: true

require "utils/output"
require "deprecate_disable"
require "utils/info_display/dependencies"
require "utils/info_display/installation"

module Utils
  # Shared presentation helpers for formula and cask information.
  module InfoDisplay
    extend Utils::Output::Mixin

    class InstalledVersion < T::Struct
      const :name, String
      const :version, String
      const :size, String
      const :linked, T::Boolean
      const :details, T::Array[String]
      const :warning, T.nilable(String), default: nil
    end

    class Title < T::Struct
      const :shadowed, T::Boolean, default: false
      const :display_names, T::Array[String], default: []
      const :version, T.nilable(String), default: nil
      const :installed_version, T.nilable(String), default: nil
      const :installed, T::Boolean, default: false
      const :outdated, T::Boolean, default: false
      const :warning, T::Boolean, default: false
      const :removed, T::Boolean, default: false
      const :stable, T::Boolean, default: false
      const :bottled, T::Boolean, default: false
      const :head, T::Boolean, default: false
      const :keg_only, T::Boolean, default: false
      const :auto_updates, T::Boolean, default: false
    end

    sig {
      params(title: Title, name: String, deprecated: T::Boolean, disabled: T::Boolean, incompatible: T::Boolean,
             can_install: T::Boolean, package_type: T.nilable(String)).returns(String)
    }
    def self.package_title(title, name:, deprecated: false, disabled: false, incompatible: false, can_install: true,
                           package_type: nil)
      name = pretty_install_status(
        name, installed: title.installed, outdated: title.outdated, warning: title.warning,
              removed: title.removed, deprecated:, disabled:, incompatible:, can_install:, bold: true
      )
      heading = oh1_title(name).to_s
      heading += " (#{title.display_names.join(", ")})" if title.display_names.any?
      versions = []
      if (title_version = title.version)
        version = title.stable ? "stable #{title_version}" : title_version
        version += " (bottled)" if title.bottled
        versions << version
      end
      versions << "HEAD" if title.head
      if title.outdated && title.installed_version && versions.any?
        versions[0] = "#{title.installed_version} → #{versions[0]}"
      end
      heading += ": #{versions.join(", ")}"
      heading += " (auto updates)" if title.auto_updates
      heading += " (#{package_type})" if package_type
      heading += " [keg-only]" if title.keg_only
      heading
    end

    sig { params(formula_or_cask: T.any(Formula, Cask::Cask), installed: T::Boolean).returns(T::Array[String]) }
    def self.metadata_lines(formula_or_cask, installed:)
      return [] unless $stdout.tty?

      if installed && formula_or_cask.pinned?
        pinned = "Pinned: #{formula_or_cask.pinned_version}"
        pin_path = if formula_or_cask.is_a?(Formula)
          FormulaPin.new(formula_or_cask).path
        else
          formula_or_cask.pin_path
        end
        pinned_time = pin_path_mtime(pin_path)
        pinned << " on #{formatted_time(pinned_time)}" if pinned_time
        [pinned]
      elsif !installed && formula_or_cask.is_a?(Formula) && formula_installs_from_source?(formula_or_cask)
        ["Installs from source: yes"]
      else
        []
      end
    end

    sig {
      params(
        title:               Title,
        formula_or_cask:     T.any(Formula, Cask::Cask),
        installation_status: T::Array[String],
        source_url:          T.nilable(String),
        installed_versions:  T::Array[InstalledVersion],
        verbose:             T::Boolean,
        license:             T.nilable(T.any(String, Symbol, T::Hash[T.nilable(T.any(Symbol, String)), T.untyped])),
        shadowed_by:         T.nilable(String),
        aliases:             T::Array[String],
        old_names:           T::Array[String],
        conflicts:           T::Array[String],
        installed_conflicts: T::Array[String],
      ).returns(String)
    }
    def self.package_summary(
      title:,
      formula_or_cask:,
      installation_status:,
      source_url:,
      installed_versions:,
      verbose:,
      license: nil,
      shadowed_by: nil,
      aliases: [],
      old_names: [],
      conflicts: [],
      installed_conflicts: []
    )
      deprecation = DeprecateDisable.message(formula_or_cask)
      deprecation = deprecation.chomp.sub(/\A./, &:upcase) if deprecation.present?
      installed_title = if verbose && formula_or_cask.is_a?(Formula)
        "Installed Kegs and Versions"
      else
        "Installed Versions"
      end
      incompatible = formula_or_cask.incompatible?
      tap = formula_or_cask.tap
      package_type = formula_or_cask.is_a?(Formula) ? "Formula" : "Cask"
      title_name = title.shadowed ? Utils.fully_qualified_name(formula_or_cask) : formula_or_cask.full_name
      [
        package_title(title, deprecated: formula_or_cask.deprecated?, disabled: formula_or_cask.disabled?,
                             incompatible:, name: title_name, package_type:,
                             can_install: formula_or_cask.valid_platform? && !formula_or_cask.disabled? &&
                                          !incompatible),
        (if shadowed_by
           name = Utils.name_or_token(formula_or_cask)
           Formatter.warning("`#{name}` shadows `#{shadowed_by}/#{name}`.", label: "Warning")
        end),
        formula_or_cask.desc,
        (Formatter.url(formula_or_cask.homepage) if formula_or_cask.homepage),
        deprecation,
        ("Aliases: #{aliases.join(", ")}" if aliases.any?),
        ("Old Names: #{old_names.join(", ")}" if old_names.any?),
        (if installed_conflicts.any?
           "#{Formatter.warning("Conflicts with installed:")}\n  #{installed_conflicts.join("\n  ")}"
        end),
        ("Conflicts with:\n  #{conflicts.join("\n  ")}" if installed_conflicts.empty? && conflicts.any?),
        *installation_status,
        ("Tap: #{tap.name}" if tap && !tap.official?),
        ("From: #{Formatter.url(source_url)}" if source_url),
        ("License: #{SPDX.license_expression_to_string(license)}" if license.present?),
        *metadata_lines(formula_or_cask, installed: title.installed),
        installed_versions_section(installed_versions, title: installed_title, show_details: verbose),
      ].compact.join("\n")
    end

    sig { params(title: String, lines: T::Array[String]).returns(String) }
    def self.section(title, lines)
      [ohai_title(title), *lines].join("\n")
    end
  end
end
