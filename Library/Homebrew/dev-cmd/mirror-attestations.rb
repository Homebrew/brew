# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "api"
require "attestation"
require "formula"
require "github_packages"

module Homebrew
  module DevCmd
    class MirrorAttestations < AbstractCommand
      # Formulae read from GitHub Packages at once.
      FORMULAE_PER_BATCH = 32
      MAX_LIST_ATTEMPTS = 5
      PUBLISHED = "Already published"
      MIRRORED = "Published by this run"
      UNPINNED = "Published by this run but not pinned"
      UNPUBLISHED = "Valid attestation to publish"
      UNATTESTED = "Without a valid attestation"
      UNREBUILDABLE = "Without a valid attestation for a system no longer built"
      FAILED = "Failed"

      # A current bottle and its own manifest as GitHub Packages serves it.
      class PublishedBottle < T::Struct
        const :bottle, ::Bottle
        const :manifest_sha256, String
        const :manifest, String
        const :bundle, T.nilable(String)
      end

      # A formula's bottles and the image index its bottle block pins.
      class Image < T::Struct
        const :formula, Formula
        const :name, String
        const :tag, String
        const :index, String
        const :bottles, T::Array[PublishedBottle]
      end

      class Report < T::Struct
        const :bottles, T::Hash[String, Integer], factory: -> { {} }
        # Sizes in bytes of the valid bundles seen, by signer, bundle format and log entry kind.
        const :census, T::Hash[T::Array[String], T::Array[Integer]], factory: -> { {} }
        const :problems, T::Array[String], factory: -> { [] }
        # Whether every formula was counted, which a run that stops early has not done.
        prop :complete, T::Boolean, default: false

        sig { params(outcome: String, count: Integer).void }
        def add(outcome, count = 1)
          bottles[outcome] = bottles.fetch(outcome, 0) + count
        end
      end

      cmd_args do
        description <<~EOS
          Publish the attestation of each current Homebrew/core bottle that was
          uploaded to GitHub Packages without one. Attestations are listed from
          the GitHub API, verified as an install verifies them and added to the
          bottle's manifest. The new image index is then pinned as the
          `manifest_sha256` of the formula's bottle block and committed. Bottles
          that already have a valid attestation published are left alone.

          Mirrors every formula in Homebrew/core unless <formula> are given.
        EOS
        switch "-n", "--dry-run",
               description: "Print what would be published rather than publishing, pinning or committing it."

        named_args :formula

        # A migration: remove this command once every current bottle has a published attestation.
        hide_from_man_page!
      end

      sig { override.void }
      def run
        tap = CoreTap.instance
        raise TapUnavailableError, tap.name unless tap.installed?

        unless args.dry_run?
          Utils::Git.set_name_email!
          Utils::Git.setup_gpg!
        end
        github_packages = GitHubPackages.new
        report = Report.new
        Homebrew::API.with_no_api_env do
          formulae = (args.named.presence || tap.formula_names).filter_map do |name|
            formula = Formulary.factory("#{tap.name}/#{name.delete_prefix("#{tap.name}/")}")
            formula if formula.bottle_specification.checksums.any?
          end.uniq(&:name)
          formulae.each_slice(FORMULAE_PER_BATCH) do |batch|
            threads = batch.map do |formula|
              # Reads a formula's pinned image index, as an install from the tap does, and
              # the manifest of each bottle in its bottle block, which downloads no bottle.
              Thread.new do
                spec = formula.bottle_specification
                raise "bottle block has no `manifest_sha256`" if spec.manifest_sha256.nil?

                bottles = spec.collector.tags.filter_map { |tag| formula.bottle_for_tag(tag) }
                index = bottles.fetch(0).github_packages_manifest_resource
                raise "bottles are not on GitHub Packages" if index.nil?

                index.fetch(quiet: true)
                manifest_sha256s = index.platform_manifest_sha256s
                name = "homebrew/core/#{GitHubPackages.image_formula_name(formula.name)}"
                authorization = github_packages.authorization(name, dry_run: args.dry_run?)
                Image.new(formula:, name:, tag: index.version.to_s, index: index.cached_download.read,
                          bottles: bottles.map do |bottle|
                            manifest_sha256 = manifest_sha256s.fetch([index.image_ref(bottle.tag),
                                                                      bottle.resource.checksum&.hexdigest])
                            manifest = github_packages.manifest(authorization, name, "sha256:#{manifest_sha256}",
                                                                GitHubPackages::MANIFEST_MEDIA_TYPE)
                            bundle = JSON.parse(manifest).fetch("annotations")[GitHubPackages::ATTESTATION_ANNOTATION]
                            # A published bundle that an install would reject fails the formula.
                            Homebrew::Attestation.verify_core_bottle_bundles([bundle], bottle) if bundle
                            PublishedBottle.new(bottle:, manifest_sha256:, manifest:, bundle:)
                          end)
              rescue => e
                [formula, e.message.lines.first.to_s.chomp]
              end
            end
            images = threads.filter_map do |thread|
              result = thread.value
              next result if result.is_a?(Image)

              formula, message = result
              report.add(FAILED, formula.bottle_specification.checksums.count)
              report.problems << "#{formula.name}: #{message}"
              nil
            end
            bundles = listed_bundles(images.flat_map do |image|
              image.bottles.reject(&:bundle).filter_map { |published| published.bottle.resource.checksum&.hexdigest }
            end)
            images.each { |image| mirror(github_packages, image, bundles, report) }
          end
          report.complete = true
        ensure
          summary = summary(report)
          puts summary
          if (github_step_summary = ENV["GITHUB_STEP_SUMMARY"].presence)
            File.open(github_step_summary, "a") { |file| file.puts summary }
          end
        end
        Homebrew.failed = true if report.bottles.key?(FAILED)
      end

      private

      # The bundles GitHub lists for each bottle SHA-256: those of homebrew-core's organisation, none
      # of which need be one homebrew-core signed, and then those of the backfill.
      sig { params(digests: T::Array[String]).returns(T::Hash[String, T::Array[String]]) }
      def listed_bundles(digests)
        return {} if digests.empty?

        [Homebrew::Attestation::HOMEBREW_CORE_REPO,
         Homebrew::Attestation::BACKFILL_REPO].reduce({}) do |bundles, repo|
          attempts = 0
          begin
            # Sorted, so that a later run picks the same bundle and builds the same manifest.
            bundles.merge(
              Homebrew::Attestation.bulk_list_bundles(Homebrew::Attestation.signing_organisation(repo), digests)
                                   .transform_values(&:sort),
            ) { |_, core, backfill| core + backfill }
          rescue GitHub::API::AuthenticationFailedError, GitHub::API::MissingAuthenticationError
            raise
          rescue GitHub::API::Error, JSON::ParserError => e
            raise if (attempts += 1) >= MAX_LIST_ATTEMPTS

            if e.is_a?(GitHub::API::RateLimitExceededError)
              GitHub::API.sleep_for_rate_limit(e)
            else
              Utils.exponential_backoff_sleep(attempts) do |wait|
                opoo "Retrying in #{wait}s after failing to list attestations: #{e}"
              end
            end
            retry
          end
        end
      end

      # Publishes the listed bundle of each bottle that lacks one and pins the image index that results.
      sig {
        params(github_packages: GitHubPackages, image: Image, bundles: T::Hash[String, T::Array[String]],
               report: Report).void
      }
      def mirror(github_packages, image, bundles, report)
        mirrored = image.bottles.to_h do |published|
          bottle = published.bottle
          bundle = published.bundle
          report.add(PUBLISHED) if bundle
          listed = bundles.fetch(bottle.resource.checksum&.hexdigest.to_s, [])
          # Each is offered, as a run that stopped before pinning may have published another than the first.
          valid = listed.select do |listed_bundle|
            Homebrew::Attestation.verify_core_bottle_bundles([listed_bundle], bottle)
          rescue Homebrew::Attestation::InvalidAttestationError
            false
          end
          bundle ||= valid.first || Homebrew::Attestation.verify_core_bottle_bundles(listed, bottle).first
          parsed = JSON.parse(bundle)
          material = parsed.fetch("verificationMaterial")
          certificate = material.dig("certificate", "rawBytes") ||
                        material.dig("x509CertificateChain", "certificates", 0, "rawBytes")
          signer = OpenSSL::X509::Certificate.new(certificate.unpack1("m"))
                                             .extensions
                                             .find { |extension| extension.oid == "subjectAltName" }
                                             &.value
                                             .to_s
          log_entry = material.dig("tlogEntries", 0, "kindVersion").values_at("kind", "version").join(" ")
          (report.census[[signer.delete_prefix("URI:"), parsed.fetch("mediaType"), log_entry]] ||= []) <<
            bundle.bytesize
          [published.manifest_sha256, (valid unless published.bundle)]
        rescue Homebrew::Attestation::InvalidAttestationError => e
          # Only a bottle that can be rebottled is named: an install accepts the others without an attestation.
          if Homebrew::Attestation.required?(published.bottle.tag, image.formula.name)
            report.add(UNATTESTED)
            rejections = e.message.tr("\n", " ")
            report.problems << "#{published.bottle.filename}: #{rejections}"
          else
            report.add(UNREBUILDABLE)
          end
          [published.manifest_sha256, nil]
        end.compact
        return if mirrored.empty?

        formula = image.formula
        index_sha256 = github_packages.add_attestations(
          image.name, image.tag, image.index,
          image.bottles.to_h { |published| [published.manifest_sha256, published.manifest] },
          mirrored, dry_run: args.dry_run?
        )
        return report.add(UNPUBLISHED, mirrored.count) if args.dry_run?

        path = formula.path
        pinned = path.read
        # Only the pin of the image index the attestations were added to is replaced.
        old_pin = /^( *manifest_sha256\b.*?)#{formula.bottle_specification.manifest_sha256}/
        raise "bottle block has changed since its attestations were listed" unless pinned.match?(old_pin)

        begin
          path.atomic_write(pinned.sub(old_pin, "\\1#{index_sha256}"))
          SystemCommand.safe_system "git", "-C", path.dirname.to_s, "commit", "--quiet",
                                    "--message=#{formula.name}: update #{formula.pkg_version} bottle.",
                                    "--", path.to_s
          committed = true
        ensure
          # A later run only pins and commits the published index for a block that does not pin it yet.
          # Also when interrupted, which no `rescue` here sees.
          path.atomic_write(pinned) unless committed
        end
        report.add(MIRRORED, mirrored.count)
      rescue => e
        Homebrew.failed = true
        # An install reads the image index the bottle block pins, so an attestation is not counted before then.
        report.add(index_sha256 ? UNPINNED : FAILED, mirrored&.count.to_i)
        message = e.message.lines.first.to_s.chomp
        report.problems << "#{image.formula.name}: #{message}"
      end

      # Coverage of current bottles and a census of their bundles, as Markdown.
      sig { params(report: Report).returns(String) }
      def summary(report)
        title = "## Bottle attestations on GitHub Packages"
        title += " (dry run)" if args.dry_run?
        attested = report.bottles.fetch_values(PUBLISHED, MIRRORED) { 0 }.sum
        total = report.bottles.values.sum
        row = ->(cells) { format("| %s |", cells.join(" | ")) }
        [
          title, "",
          "#{attested} of #{total} current bottles have a valid attestation published.",
          *("The run stopped early, so this only counts the bottles it got to." unless report.complete), "",
          row.call(%w[Bottles Count]), "|---|---|",
          *report.bottles.map(&row), "",
          row.call(["Signer", "Bundle format", "Log entry", "Bottles", "Bundle bytes"]), "|---|---|---|---|---|",
          *report.census.sort.map { |key, sizes| row.call([*key, sizes.count, sizes.minmax.uniq.join(" to ")]) },
          "", *report.problems.map { |problem| "- #{problem}" }
        ].join("\n")
      end
    end
  end
end
