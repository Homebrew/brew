# typed: strict
# frozen_string_literal: true

require "json"
require "cmd/info"
require "cask/cask_loader"
require "utils/output"
require "utils/info_display"

module Cask
  class Info
    extend ::Utils::Output::Mixin

    sig { params(cask: Cask, verbose: T::Boolean, shadowed_by: T.nilable(Tap)).returns(String) }
    def self.get_info(cask, verbose: false, shadowed_by: nil)
      require "cask/installer"

      installed = cask.installed?(from_tap: true)
      outdated = installed && cask.outdated?
      installed_conflicts = begin
        Installer.new(cask).installed_conflicts.sort
      rescue => e
        odebug e
        []
      end
      summary = ::Utils::InfoDisplay.package_summary(
        formula_or_cask:     cask,
        title:               ::Utils::InfoDisplay::Title.new(
          shadowed:          cask.installed_name_from_other_tap.present?,
          display_names:     cask.name,
          version:           cask.version.to_s,
          installed_version: (cask.installed_version.presence if outdated),
          installed:,
          outdated:,
          auto_updates:      cask.auto_updates == true,
        ),
        shadowed_by:         shadowed_by&.name,
        conflicts:           cask.conflicts_with.to_h.fetch(:cask, []).sort,
        installed_conflicts:,
        installation_status: [installation_info(cask, installed:)],
        source_url:          repo_url(cask),
        installed_versions:  installed_section_rows(cask),
        verbose:,
      )
      output = "#{summary}\n"
      deps = deps_info(cask, mark_uninstalled: installed)
      output << deps if deps
      require "cask_dependent"
      requirements = CaskDependent.new(cask).requirements.grep_v(CaskDependent::Requirement)
      if requirements.present?
        requirements_section = ::Utils::InfoDisplay.requirements_section(
          requirements, omit_macos_linux: !cask.supports_linux?
        )
        output << "#{requirements_section}\n" if requirements_section
      end
      language = language_info(cask)
      output << language if language
      artifacts = artifact_info(cask)
      output << "#{artifacts}\n" if artifacts
      if verbose
        binaries = cask.artifacts.grep(Artifact::Binary).map { |binary| binary.target.basename.to_s }
        if binaries.present?
          binaries_section = ::Utils::InfoDisplay.binaries_section(binaries).chomp
          output << "#{binaries_section}\n"
        end
      end
      caveats = Installer.caveats(cask)
      output << caveats if caveats
      output
    end

    sig { params(cask: Cask, args: Homebrew::Cmd::Info::Args, shadowed_by: T.nilable(Tap)).void }
    def self.info(cask, args:, shadowed_by: nil)
      puts get_info(cask, verbose: args.verbose?, shadowed_by:)

      return unless cask.tap&.core_cask_tap?

      require "utils/analytics"
      ::Utils::Analytics.cask_output(cask, args:)
    end

    sig { params(cask: Cask, installed: T::Boolean).returns(String) }
    def self.installation_info(cask, installed:)
      return "Not installed" unless installed
      return "No installed version" if cask.installed_version.blank?

      ::Utils::InfoDisplay.installation_status(Tab.for_cask(cask))
    end

    sig { params(cask: Cask).returns(T::Array[::Utils::InfoDisplay::InstalledVersion]) }
    def self.installed_section_rows(cask)
      base_token = cask.token.split("@", 2).fetch(0)
      matching_token = ->(token) { token == base_token || token.start_with?("#{base_token}@") }
      tokens = Caskroom.tokens
      renamed_tokens = (tokens.empty? ? [] : Tap.to_a).flat_map do |tap|
        (tap.cask_renames.keys | tap.tap_migrations.keys).intersection(tokens).select do |token|
          resolved = CaskLoader.tap_cask_token_type("#{tap}/#{token}", warn: false)
          resolved && matching_token.call(resolved.first)
        end
      end
      related_tokens = tokens.select { |token| matching_token.call(token) || renamed_tokens.include?(token) }
      related_casks = [*Caskroom.casks(tokens: related_tokens), cask].uniq(&:token).select do |other|
        other.token == base_token || other.token.start_with?("#{base_token}@")
      end
      related_casks.sort_by(&:full_name).filter_map do |installed_cask|
        installed_version = installed_cask.installed_version(from_tap: true)
        next if installed_version.blank?

        versioned_staged_path = installed_cask.caskroom_path.join(installed_version)
        path_exists = versioned_staged_path.exist?
        size = if path_exists
          path_details = versioned_staged_path.children.sum(&:disk_usage)
          "(#{Formatter.disk_usage_readable(path_details)})"
        else
          ""
        end
        details = path_exists ? ["Caskroom: #{versioned_staged_path}"] : []
        if (tab = Tab.for_cask(installed_cask)).tabfile&.exist?
          details << tab.to_s
        end

        outdated = installed_cask.outdated?
        name = pretty_install_status(installed_cask.full_name, installed: true, outdated:)
        version = installed_version
        latest = installed_cask.version.to_s
        version = "#{version} → #{latest}" if outdated && latest != version
        ::Utils::InfoDisplay::InstalledVersion.new(
          name:,
          version:,
          size:,
          linked: false,
          details:,
          warning: ("#{versioned_staged_path} (#{Formatter.error("does not exist")})" unless path_exists),
        )
      end
    end
  end

  require_relative "info/details"
end
