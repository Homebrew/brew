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
          attestations published with them. This fetches each bottle's manifest, which
          holds its attestation, and verifies it for the bottle's checksum in the
          formula. It does not download the bottles: `brew fetch` checks one against
          that checksum.
        EOS
        flag   "--os=",
               description: "Verify bottles for the given operating system. " \
                            "(Pass `all` to verify for all operating systems.)"
        flag   "--arch=",
               description: "Verify bottles for the given CPU architecture. " \
                            "(Pass `all` to verify for all architectures.)"
        flag   "--bottle-tag=",
               description: "Verify the bottle for the given tag."
        switch "--deps",
               description: "Also verify the bottles of dependencies of any listed <formula>."
        switch "-f", "--force",
               description: "Remove previously cached manifests and re-fetch them."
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
                begin
                  # Its own manifest holds a bottle's attestation; a bottle block names only the index listing it.
                  index = bottle.github_packages_manifest_resource
                  index&.clear_cache if args.force?
                  bottle.fetch_tab
                  manifest = bottle.github_packages_platform_manifest_resource
                  manifest.clear_cache if args.force? && manifest && !manifest.equal?(index)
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
