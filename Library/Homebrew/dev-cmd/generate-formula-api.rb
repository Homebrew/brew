# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "api"
require "api/generation"
require "executables_db"
require "fileutils"
require "formula"
require "utils/analytics/vulnerabilities"
require "vulns/advisory_database"

module Homebrew
  module DevCmd
    class GenerateFormulaApi < AbstractCommand
      include Homebrew::API::Generation

      FORMULA_JSON_TEMPLATE = <<~EOS
        ---
        layout: formula_json
        ---
        {{ content }}
      EOS

      cmd_args do
        description <<~EOS
          Generate `homebrew/core` API data files for <#{HOMEBREW_API_WWW}>.
          The generated files are written to the current directory.
        EOS
        switch "-n", "--dry-run",
               description: "Generate API data without writing it to files."

        named_args :none

        hide_from_man_page!
      end

      sig { override.void }
      def run
        tap = CoreTap.instance
        raise TapUnavailableError, tap.name unless tap.installed?

        unless args.dry_run?
          directories = ["_data/formula", "api/formula", "formula", "api/internal"]
          FileUtils.rm_rf directories + ["_data/formula_canonical.json"]
          FileUtils.mkdir_p directories
        end

        executables_path = Pathname("api/internal/executables.txt")
        # Use the existing executables database as the API generation source.
        # It is generated from GitHub Packages metadata, not generated API JSON.
        if !args.dry_run? &&
           !Homebrew::API.download_executables_file_from_github_packages!(executables_path)
          odie "Failed to download #{executables_path}"
        end
        executables = ExecutablesDB.new(executables_path.to_s).to_hash
        # An advisory-database or network failure must not break the API build;
        # the `vulnerabilities` field is omitted and the build proceeds.
        advisories = begin
          Homebrew::Vulns::AdvisoryDatabase.load
        rescue Homebrew::Vulns::CachedFeed::Error, ErrorDuringExecution => e
          error_message = e.message.lines.first&.strip
          opoo "Skipping vulnerabilities field: #{error_message}"
          nil
        end

        Homebrew::API.with_no_api_env do
          File.write("api/formula_tap_migrations.json", JSON.dump(tap.tap_migrations)) unless args.dry_run?

          Formulary.enable_factory_cache!
          Formula.generating_hash!

          latest_macos = MacOSVersion.new((HOMEBREW_MACOS_NEWEST_UNSUPPORTED.to_i - 1).to_s).to_sym
          all_formulae = Homebrew::SimulateSystem.with(os: latest_macos, arch: :arm) do
            formula_data(tap, executables) do |formula, data|
              vulns = advisories&.status_for(formula.name, formula.pkg_version)
              data["vulnerabilities"] = vulns if vulns

              write_package_page("formula", formula.name, data, FORMULA_JSON_TEMPLATE) unless args.dry_run?
            end
          end

          canonical_json = JSON.pretty_generate(tap.formula_renames.merge(tap.alias_table))
          File.write("_data/formula_canonical.json", "#{canonical_json}\n") unless args.dry_run?

          unless args.dry_run?
            Utils::Analytics.write_api(
              "security", "current",
              Utils::Analytics::Vulnerabilities.catalogue(all_formulae, available: !advisories.nil?,
                                                                        revision:  tap.git_head)
            )
          end

          OnSystem::VALID_OS_ARCH_TAGS.each do |bottle_tag|
            formulae = serialise_formulae(all_formulae, bottle_tag)

            json_contents = {
              formulae:,
              aliases:        tap.alias_table,
              renames:        tap.formula_renames,
              tap_git_head:   tap.git_head,
              tap_migrations: tap.tap_migrations,
            }

            File.write("api/internal/formula.#{bottle_tag}.json", JSON.generate(json_contents)) unless args.dry_run?
          end
        end
      end
    end
  end
end
