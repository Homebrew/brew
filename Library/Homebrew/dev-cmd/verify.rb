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
          Verify the build provenance of bottles against the Sigstore attestations
          published with them. This fetches each bottle's manifest, which
          holds its attestation, and verifies it for the bottle's checksum in the
          formula. It does not download the bottles: `brew fetch` checks one against
          that checksum. A bottle that has no attestation is only warned about if it
          is from a tap that does not attest its bottles or for a system that Homebrew
          no longer builds bottles for.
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

      sig { override.void }
      def run
        tap = verification_tap

        json = args.json?
        disabled_formulae = []
        bottles = tap ? tap_bottles(tap, disabled_formulae) : requested_bottles

        download_queue = Homebrew::DownloadQueue.new(force: args.force?)
        manifests_fetched = 0
        fetch_seconds = 0.0
        attestations = []
        verified = 0
        unattested = []
        failures = {}
        # The bottle and manifest checksums that the tap and the registry give for each formula and tag.
        checksums = {}
        bottles.each_slice(BOTTLES_PER_FETCH) do |slice|
          fetch_started = Time.now
          fetched_manifests = fetch_manifests(slice, download_queue)
          fetch_seconds += Time.now - fetch_started

          slice.each do |bottle|
            attestation = verify_bottle(bottle, checksums)
            verified += 1
            # A catalogue of statements does not fit in memory either.
            if tap.nil?
              attestations << attestation
              oh1 "#{bottle.filename} has a valid attestation" unless json
            end
          rescue Homebrew::Attestation::UnsupportedTapError,
                 Homebrew::Attestation::MissingAttestationError,
                 Homebrew::Attestation::InvalidAttestationError,
                 Resource::BottleManifest::Error, ChecksumMismatchError => e
            if optional_attestation_missing?(e, bottle)
              unattested << bottle.filename.to_s
              if tap.nil?
                opoo "#{bottle.filename} has no attestation, " \
                     "which a bottle of its tap for #{bottle.tag} does not need."
              end
              next
            end

            # A bottle that failed before the registry gave its checksums is not compared with the JSON API too.
            checksums[[bottle.name, bottle.tag.to_sym]] ||= nil
            failures[bottle.filename.to_s] = e.message
            ofail <<~ERR
              Failed to verify #{bottle.filename} with tag #{bottle.tag} due to error:

              #{e}
            ERR
          end

          manifests_fetched += fetched_manifests.count
          # Every lookup of a download lists the cache, which a catalogue of manifests makes slow.
          fetched_manifests.each(&:clear_cache) if tap
        end
        download_queue.shutdown

        check_api_bottles(tap.formula_names - disabled_formulae, checksums, failures) if tap&.core_tap?

        report_verification(tap, attestations, bottles, verified, unattested, failures:, disabled_formulae:,
                            manifests_fetched:, fetch_seconds:, json:)
        Homebrew.failed = true if failures.any?
      end

      private

      sig {
        params(tap: T.nilable(Tap), attestations: T::Array[T::Hash[String, T.anything]],
               bottles: T::Array[::Bottle], verified: Integer, unattested: T::Array[String],
               failures: T::Hash[String, String], disabled_formulae: T::Array[String], manifests_fetched: Integer,
               fetch_seconds: Float, json: T::Boolean)
          .void
      }
      def report_verification(tap, attestations, bottles, verified, unattested, failures:, disabled_formulae:,
                              manifests_fetched:, fetch_seconds:, json:)
        if tap.nil?
          puts attestations.to_json if json
        elsif json
          puts JSON.pretty_generate(bottles: bottles.count, verified:, unattested:, failures:,
                                    disabled_formulae:, manifests_fetched:,
                                    fetch_seconds:     fetch_seconds.round(1))
        else
          ohai "#{verified} of #{bottles.count} bottles have a valid attestation"
          puts <<~EOS
            #{unattested.count} have none and do not need one.
            #{failures.count} failed.
            #{disabled_formulae.count} formulae are disabled and were not checked.
            Fetched #{manifests_fetched} manifests in #{fetch_seconds.round(1)} seconds.
          EOS
        end
      end

      sig { params(error: StandardError, bottle: ::Bottle).returns(T::Boolean) }
      def optional_attestation_missing?(error, bottle)
        error.is_a?(Homebrew::Attestation::MissingAttestationError) &&
          !Homebrew::Attestation.required?(bottle.tag, bottle)
      end

      sig { returns(T.nilable(Tap)) }
      def verification_tap
        tap = args.tap&.then { |name| Tap.fetch(name) }
        if tap.nil? == args.no_named?
          raise UsageError, "This command requires either a <formula> argument or `--tap`."
        end

        tap
      end

      sig { params(tap: Tap, disabled_formulae: T::Array[String]).returns(T::Array[::Bottle]) }
      def tap_bottles(tap, disabled_formulae)
        raise TapUnavailableError, tap.name unless tap.installed?

        check_api_revision(tap) if tap.core_tap?

        # The JSON API has only this system's bottle of each formula and not the index that the tap pins.
        Homebrew::API.with_no_api_env do
          tap.formula_names.flat_map do |name|
            formula = Formulary.factory(name)
            # Nothing installs or rebottles a disabled formula: the only bottles that are left out.
            if formula.disabled?
              disabled_formulae << name
              next []
            end

            formula.bottle_specification.collector.tags.filter_map { |tag| formula.bottle_for_tag(tag) }
          end
        end
      end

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

      sig { returns(T::Array[::Bottle]) }
      def requested_bottles
        formulae = args.named.to_formulae
        formulae = formulae.flat_map { |f| [f, *f.recursive_dependencies.map(&:to_formula)] } if args.deps?
        formulae.uniq.flat_map do |formula|
          args.os_arch_combinations.filter_map do |os, arch|
            SimulateSystem.with(os:, arch:) do
              bottle_tag = Utils::Bottles::Tag.from_arg(args.bottle_tag&.to_sym, os:, arch:)
              bottle = formula.bottle_for_tag(bottle_tag)
              opoo "Bottle for tag #{bottle_tag.to_sym.inspect} is unavailable." if bottle.nil?
              bottle
            end
          end
        end
      end

      sig {
        params(names: T::Array[String], checksums: T::Hash[[String, Symbol], T.nilable([String, String])],
               failures: T::Hash[String, String]).void
      }
      def check_api_bottles(names, checksums, failures)
        OnSystem::VALID_OS_ARCH_TAGS.each do |tag|
          SimulateSystem.with_tag(tag) do
            names.each do |name|
              api_bottle = Homebrew::API::Internal.formula_hash(name) || {}
              bottle_tag = api_bottle["bottle_tag"]&.delete_prefix(":")&.to_sym || tag.to_sym
              # A formula whose one bottle is for every platform has it for this one, whatever the API has.
              registry_checksums = checksums.fetch([name, bottle_tag]) { checksums.fetch([name, :all], [nil, nil]) }
              next if registry_checksums.nil?
              next if registry_checksums == api_bottle.values_at("bottle_checksum", "bottle_manifest_checksum")

              failures["#{name} (#{tag} API)"] =
                "The JSON API names another bottle or manifest than the tap and the registry do."
              ofail "The JSON API for #{tag} names another bottle or manifest for #{name} " \
                    "than the tap and the registry do."
            end
          end
          # The API of every platform does not fit in memory at once.
          Homebrew::API::Internal.clear_cache
        end
      end
    end
  end
end
