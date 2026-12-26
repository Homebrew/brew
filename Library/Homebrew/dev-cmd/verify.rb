# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "api"
require "attestation"
require "download_queue"
require "formula"
require "tap"

module Homebrew
  module DevCmd
    class Verify < AbstractCommand
      cmd_args do
        description <<~EOS
          Verify the build provenance of `homebrew/core` bottles against the Sigstore
          attestations published with them. This fetches each bottle's manifest, which
          holds its attestation, and verifies it for the bottle's checksum in the
          formula. It does not download the bottles: `brew fetch` checks one against
          that checksum. A bottle that has no attestation is only warned about if it
          is for a system that Homebrew no longer builds bottles for.
        EOS
        flag   "--os=",
               description: "Verify bottles for the given operating system. " \
                            "(Pass `all` to verify for all operating systems.)"
        flag   "--arch=",
               description: "Verify bottles for the given CPU architecture. " \
                            "(Pass `all` to verify for all architectures.)"
        flag   "--bottle-tag=",
               description: "Verify the bottle for the given tag."
        flag   "--tap=",
               description: "Verify every bottle of every formula in <tap> that is not disabled and report " \
                            "how many have a valid attestation. For `homebrew/core`, also check that the " \
                            "JSON API names the bottle and the manifest of each that the tap and the " \
                            "registry do, which needs the tap at the revision the API was generated from."
        switch "--deps",
               description: "Also verify the bottles of dependencies of any listed <formula>."
        switch "-f", "--force",
               description: "Remove previously cached manifests and re-fetch them."
        switch "-j", "--json",
               description: "Return JSON for the attestation data for each bottle or, with `--tap`, for the report."

        conflicts "--os", "--bottle-tag"
        conflicts "--arch", "--bottle-tag"
        conflicts "--tap", "--os"
        conflicts "--tap", "--arch"
        conflicts "--tap", "--bottle-tag"
        conflicts "--tap", "--deps"

        named_args [:formula]
      end

      BOTTLES_PER_FETCH = 2_000

      sig { params(tap: Tap).void }
      def check_api_revision(tap)
        # Every bottle is compared with the JSON API below, which only the revision it was generated from allows.
        OnSystem::VALID_OS_ARCH_TAGS.each do |tag|
          api_revision = SimulateSystem.with_tag(tag) { Homebrew::API::Internal.formula_tap_git_head }
          Homebrew::API::Internal.clear_cache
          next if api_revision == tap.git_head

          odie <<~EOS
            The JSON API for #{tag} was generated from #{tap} #{api_revision}
            and #{tap.git_head} is checked out.
            Check that revision out to compare every bottle with the API. If the API was
            regenerated while this read it, remove #{Homebrew::API::HOMEBREW_CACHE_API} first.
          EOS
        end
      end

      private

      sig {
        params(slice: T::Array[::Bottle], download_queue: Homebrew::DownloadQueue)
          .returns(T::Array[Resource::BottleManifest])
      }
      def fetch_manifests(slice, download_queue)
        # Its own manifest holds a bottle's attestation; a bottle block names only the
        # index listing it, which has to be there before that manifest can be named.
        manifest_resources = [:github_packages_manifest_resource, :github_packages_platform_manifest_resource]
        fetched_manifests = {}
        manifest_resources.each do |manifest_resource|
          slice.each do |bottle|
            manifest = bottle.public_send(manifest_resource)
            next if manifest.nil? || (!args.force? && manifest.downloaded_and_valid?)

            download_queue.enqueue(manifest)
            fetched_manifests[manifest.cached_download] = manifest
          rescue Resource::BottleManifest::Error, ChecksumMismatchError
            # Reported for the bottle below.
            next
          end
          # A manifest that cannot be fetched fails its bottle below and not the run.
          download_queue.fetch(allow_failures: true)
        end
        fetched_manifests.values
      end

      sig {
        params(bottle: ::Bottle, checksums: T::Hash[[String, Symbol], T.nilable([String, String])])
          .returns(T::Hash[String, T.anything])
      }
      def verify_bottle(bottle, checksums)
        manifest = bottle.github_packages_platform_manifest_resource
        # Without its index, a bottle that a bottle block names has no manifest to name either.
        if bottle.github_packages_manifest_resource && !manifest&.downloaded_and_valid?
          raise Resource::BottleManifest::Error, "The manifest that holds its attestation could not be fetched."
        end

        checksums[[bottle.name, bottle.tag.to_sym]] = [bottle.resource.checksum.to_s, manifest&.checksum.to_s]
        Homebrew::Attestation.check_formula_attestation(bottle)
      ensure
        # A catalogue of manifests, each with its tab or bundle, does not fit in memory.
        [manifest, bottle.github_packages_manifest_resource].each do |resource|
          resource&.manifest_annotations = nil
        end
      end
    end

    require_relative "verify/verification"
  end
end
