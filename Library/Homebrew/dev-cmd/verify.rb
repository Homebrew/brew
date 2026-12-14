# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "attestation"

module Homebrew
  module DevCmd
    class Verify < AbstractCommand
      cmd_args do
        description <<~EOS
          Verify the build provenance of `homebrew/core` bottles against the Sigstore
          attestations published with them. This is done by first fetching the
          given bottles and then verifying their provenance.
        EOS
        flag   "--os=",
               description: "Download for the given operating system. " \
                            "(Pass `all` to download for all operating systems.)"
        flag   "--arch=",
               description: "Download for the given CPU architecture. " \
                            "(Pass `all` to download for all architectures.)"
        flag   "--bottle-tag=",
               description: "Download a bottle for given tag."
        switch "--deps",
               description: "Also download dependencies for any listed <formula>."
        switch "-f", "--force",
               description: "Remove a previously cached version and re-fetch."
        switch "-j", "--json",
               description: "Return JSON for the attestation data for each bottle."

        conflicts "--os", "--bottle-tag"
        conflicts "--arch", "--bottle-tag"

        named_args [:formula], min: 1
      end

      sig { override.void }
      def run
        bucket = if args.deps?
          args.named.to_formulae.flat_map do |formula|
            [formula, *formula.recursive_dependencies.map(&:to_formula)]
          end
        else
          args.named.to_formulae
        end.uniq

        os_arch_combinations = args.os_arch_combinations
        json_results = []
        verification_failed = T.let(false, T::Boolean)
        bucket.each do |formula|
          os_arch_combinations.each do |os, arch|
            SimulateSystem.with(os:, arch:) do
              bottle_tag = Utils::Bottles::Tag.from_arg(args.bottle_tag&.to_sym, os:, arch:)

              bottle = formula.bottle_for_tag(bottle_tag)

              if bottle
                bottle.clear_cache if args.force?
                bottle.fetch
                begin
                  # Its own manifest holds a bottle's attestation; a bottle block names only the index listing it.
                  bottle.fetch_tab
                  manifest = bottle.github_packages_platform_manifest_resource
                  manifest.fetch if manifest && !manifest.downloaded_and_valid?
                  attestation = Homebrew::Attestation.check_formula_attestation bottle
                  oh1 "#{bottle.filename} has a valid attestation" unless args.json?
                  json_results.push(attestation)
                rescue Homebrew::Attestation::UnsupportedTapError,
                       Homebrew::Attestation::MissingAttestationError,
                       Homebrew::Attestation::InvalidAttestationError,
                       Resource::BottleManifest::Error, ChecksumMismatchError, DownloadError => e
                  verification_failed = true
                  ofail <<~ERR
                    Failed to verify #{bottle.filename} with tag #{bottle_tag} due to error:

                    #{e}
                  ERR
                end
              else
                opoo "Bottle for tag #{bottle_tag.to_sym.inspect} is unavailable."
              end
            end
          end
        end

        puts json_results.to_json if args.json?
        Homebrew.failed = true if verification_failed
      end
    end
  end
end
