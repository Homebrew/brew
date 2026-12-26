# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Verify
      sig { override.void }
      def run
        tap = args.tap&.then { |name| Tap.fetch(name) }
        if tap.nil? == args.no_named?
          raise UsageError, "This command requires either a <formula> argument or `--tap`."
        end

        disabled_formulae = []
        bottles = if tap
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
        else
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
            attestations << attestation if tap.nil?
            oh1 "#{bottle.filename} has a valid attestation" if tap.nil? && !args.json?
          rescue Homebrew::Attestation::UnsupportedTapError,
                 Homebrew::Attestation::MissingAttestationError,
                 Homebrew::Attestation::InvalidAttestationError,
                 Resource::BottleManifest::Error, ChecksumMismatchError => e
            if e.is_a?(Homebrew::Attestation::MissingAttestationError) &&
               !Homebrew::Attestation.required?(bottle.tag, bottle.name)
              unattested << bottle.filename.to_s
              opoo "#{bottle.filename} has no attestation, which bottles for #{bottle.tag} do not need." if tap.nil?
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

        if tap&.core_tap?
          OnSystem::VALID_OS_ARCH_TAGS.each do |tag|
            SimulateSystem.with_tag(tag) do
              (tap.formula_names - disabled_formulae).each do |name|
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

        if tap.nil?
          puts attestations.to_json if args.json?
        elsif args.json?
          puts JSON.pretty_generate(bottles: bottles.count, verified:, unattested:, failures:,
                                    disabled_formulae:, manifests_fetched:,
                                    fetch_seconds:     fetch_seconds.round(1))
        else
          ohai "#{verified} of #{bottles.count} bottles have a valid attestation"
          puts <<~EOS
            #{unattested.count} have none and are for systems that Homebrew no longer builds bottles for.
            #{failures.count} failed.
            #{disabled_formulae.count} formulae are disabled and were not checked.
            Fetched #{manifests_fetched} manifests in #{fetch_seconds.round(1)} seconds.
          EOS
        end
        Homebrew.failed = true if failures.any?
      end
    end
  end
end
