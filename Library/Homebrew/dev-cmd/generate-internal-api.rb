# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "api"
require "api/generation"
require "download_queue"
require "executables_db"
require "fileutils"
require "formula"
require "cask/cask"

module Homebrew
  module DevCmd
    class GenerateInternalApi < AbstractCommand
      include Homebrew::API::Generation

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

          latest_macos = MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
          all_formulae, all_casks = Homebrew::SimulateSystem.with(os: latest_macos, arch: :arm) do
            [formulae_with_manifests(core_tap, executables), cask_data(cask_tap)]
          end

          OnSystem::VALID_OS_ARCH_TAGS.each do |bottle_tag|
            formulae = serialise_formulae(all_formulae, bottle_tag)
            casks = serialise_casks(all_casks, bottle_tag)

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

      private

      sig { params(tap: Tap, executables: T::Hash[String, T::Array[String]]).returns(PackageData) }
      def formulae_with_manifests(tap, executables)
        bottle_manifests = {}
        all_formulae = formula_data(tap, executables, include_compiler_variations: true) do |formula, data|
          bottle_hash = case (bottle = data["bottle"])
          when Hash
            bottle["stable"]
          end
          next if bottle_hash.nil?
          # Without one a client cannot pin the manifest that holds the bottle's attestation.
          raise "Bottle block has no `manifest_sha256`." unless bottle_hash.key?("manifest_sha256")

          # Any bottle will do: the block's digest is that of the index listing them all.
          files = bottle_hash.fetch("files")
          bottle_tag = Utils::Bottles::Tag.from_symbol(files.keys.first)
          manifest = formula.bottle_for_tag(bottle_tag)&.github_packages_manifest_resource
          bottle_manifests[manifest] = files if manifest
        end

        # Clients fetch a bottle's own manifest by the digest its pinned index
        # lists, so a missing or mismatched index must fail the run.
        download_queue = Homebrew::DownloadQueue.new
        bottle_manifests.each_key do |manifest|
          download_queue.enqueue(manifest) unless manifest.downloaded_and_valid?
        end
        download_queue.fetch
        download_queue.shutdown
        odie "Failed to download bottle manifests." if download_queue.failed_downloads.present?
        bottle_manifests.each do |manifest, files|
          manifest_sha256s = manifest.platform_manifest_sha256s
          files.each do |tag, file|
            file["manifest_sha256"] = manifest_sha256s.fetch([manifest.image_ref(tag), file.fetch("sha256")])
          end
        end
        all_formulae
      end
    end
  end
end
