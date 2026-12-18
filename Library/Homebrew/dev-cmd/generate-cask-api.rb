# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "api/generation"
require "cask/cask"
require "fileutils"
require "formula"

module Homebrew
  module DevCmd
    class GenerateCaskApi < AbstractCommand
      include Homebrew::API::Generation

      CASK_JSON_TEMPLATE = <<~EOS
        ---
        layout: cask_json
        ---
        {{ content }}
      EOS

      cmd_args do
        description <<~EOS
          Generate `homebrew/cask` API data files for <#{HOMEBREW_API_WWW}>.
          The generated files are written to the current directory.
        EOS
        switch "-n", "--dry-run",
               description: "Generate API data without writing it to files."

        named_args :none

        hide_from_man_page!
      end

      sig { override.void }
      def run
        tap = CoreCaskTap.instance
        raise TapUnavailableError, tap.name unless tap.installed?

        unless args.dry_run?
          directories = ["_data/cask", "api/cask", "cask", "api/internal"].freeze
          # `api/cask-source` is no longer generated but may remain from earlier runs.
          FileUtils.rm_rf directories + ["api/cask-source"]
          FileUtils.mkdir_p directories
        end

        Homebrew::API.with_no_api_env do
          tap_migrations_json = JSON.dump(tap.tap_migrations)
          File.write("api/cask_tap_migrations.json", tap_migrations_json) unless args.dry_run?

          Cask::Cask.generating_hash!

          latest_macos = MacOSVersion.new(HOMEBREW_MACOS_NEWEST_SUPPORTED).to_sym
          all_casks = Homebrew::SimulateSystem.with(os: latest_macos, arch: :arm) do
            cask_data(tap) do |name, data|
              write_package_page("cask", name, data, CASK_JSON_TEMPLATE) unless args.dry_run?
            end
          end

          canonical_json = JSON.pretty_generate(tap.cask_renames)
          File.write("_data/cask_canonical.json", "#{canonical_json}\n") unless args.dry_run?

          OnSystem::VALID_OS_ARCH_TAGS.each do |bottle_tag|
            casks = serialise_casks(all_casks, bottle_tag)

            json_contents = {
              casks:,
              renames:        tap.cask_renames,
              tap_git_head:   tap.git_head,
              tap_migrations: tap.tap_migrations,
            }

            File.write("api/internal/cask.#{bottle_tag}.json", JSON.generate(json_contents)) unless args.dry_run?
          end
        end
      end
    end
  end
end
