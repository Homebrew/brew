# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "api"
require "download_queue"
require "executables_db"
require "fileutils"
require "formula"
require "cask/cask"

module Homebrew
  module DevCmd
    class GenerateInternalApi < AbstractCommand
      cmd_args do
        description <<~EOS
          Generate internal API data files for <#{HOMEBREW_API_WWW}>.
          The generated files are written to the current directory.
        EOS
        switch "-n", "--dry-run",
               description: "Generate internal API data without writing it to files."

        named_args :none

        hide_from_man_page!
      end

      sig { override.void }
      def run
        core_tap = CoreTap.instance
        cask_tap = CoreCaskTap.instance
        raise TapUnavailableError, core_tap.name unless core_tap.installed?
        raise TapUnavailableError, cask_tap.name unless cask_tap.installed?

        unless args.dry_run?
          FileUtils.rm_rf "api/internal"
          FileUtils.mkdir_p "api/internal"
        end

        executables_path = Pathname("api/internal/executables.txt")
        # Use the existing executables database as the API generation source.
        # It is generated from GitHub Packages metadata, not generated API JSON.
        if !args.dry_run? &&
           !Homebrew::API.download_executables_file_from_github_packages!(executables_path)
          odie "Failed to download #{executables_path}"
        end
        executables = ExecutablesDB.new(executables_path.to_s).to_hash

        Homebrew::API.with_no_api_env do
          Formulary.enable_factory_cache!
          Formula.generating_hash!
          Cask::Cask.generating_hash!

          all_formulae = {}
          all_casks = {}
          bottle_manifests = {}
          latest_macos = MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
          Homebrew::SimulateSystem.with(os: latest_macos, arch: :arm) do
            core_tap.formula_names.each do |name|
              formula = Formulary.factory(name)
              name = formula.name
              all_formulae[name] = formula.to_hash_with_variations(include_compiler_variations: true)
              all_formulae[name]["executables"] = executables[name] if executables.key?(name)

              bottle_hash = all_formulae[name].dig("bottle", "stable")
              next if bottle_hash.nil?
              # Without one a client cannot pin the manifest that holds the bottle's attestation.
              raise "Bottle block has no `manifest_sha256`." unless bottle_hash.key?("manifest_sha256")

              # Any bottle will do: the block's digest is that of the index listing them all.
              bottle_tag = Utils::Bottles::Tag.from_symbol(bottle_hash.fetch("files").keys.first)
              bottle_manifests[name] = formula.bottle_for_tag(bottle_tag)&.github_packages_manifest_resource
            rescue
              onoe "Error while generating data for formula '#{name}'."
              raise
            end

            # Clients fetch a bottle's own manifest by the digest its pinned index
            # lists, so a missing or mismatched index must fail the run.
            download_queue = Homebrew::DownloadQueue.new
            bottle_manifests.compact!
            bottle_manifests.each_value do |manifest|
              download_queue.enqueue(manifest) unless manifest.downloaded_and_valid?
            end
            download_queue.fetch
            download_queue.shutdown
            odie "Failed to download bottle manifests." if download_queue.failed_downloads.present?
            bottle_manifests.each do |name, manifest|
              manifest_sha256s = manifest.platform_manifest_sha256s
              all_formulae.fetch(name).dig("bottle", "stable", "files").each do |tag, file|
                file["manifest_sha256"] = manifest_sha256s.fetch([manifest.image_ref(tag), file.fetch("sha256")])
              end
            end

            cask_tap.cask_files.each do |path|
              cask = Cask::CaskLoader.from_path(path)
              name = cask.token
              all_casks[name] = cask.to_hash_with_variations
            rescue
              onoe "Error while generating data for cask '#{path.stem}'."
              raise
            end
          end

          OnSystem::VALID_OS_ARCH_TAGS.each do |bottle_tag|
            formulae = all_formulae.to_h do |name, hash|
              hash = Homebrew::API::Formula::FormulaStructGenerator.generate_formula_struct_hash(hash, bottle_tag:)
                                                                   .serialize(bottle_tag:)
              [name, hash]
            end

            casks = all_casks.to_h do |token, hash|
              hash = Homebrew::API::Cask::CaskStructGenerator.generate_cask_struct_hash(hash, bottle_tag:)
                                                             .serialize
              [token, hash]
            end

            json_contents = {
              metadata:               {
                homebrew_version: HOMEBREW_VERSION,
                bottle_tag:       bottle_tag.to_s,
                generated_at:     Time.now.to_i,
              },
              formulae:,
              casks:,
              formula_aliases:        core_tap.alias_table,
              formula_renames:        core_tap.formula_renames,
              cask_renames:           cask_tap.cask_renames,
              formula_tap_git_head:   core_tap.git_head,
              cask_tap_git_head:      cask_tap.git_head,
              formula_tap_migrations: core_tap.tap_migrations,
              cask_tap_migrations:    cask_tap.tap_migrations,
            }

            File.write("api/internal/packages.#{bottle_tag}.json", JSON.generate(json_contents)) unless args.dry_run?
          end
        end
      end
    end
  end
end
