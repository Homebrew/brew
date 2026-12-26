# typed: strict
# frozen_string_literal: true

require "utils/brew_command"

require "abstract_command"
require "formula"
require "github_packages"
require "github_releases"
require "extend/hash/deep_merge"
require "bottle_transition"

module Homebrew
  module DevCmd
    class PrUpload < AbstractCommand
      cmd_args do
        description <<~EOS
          Apply the bottle commit and publish bottles to a host.
        EOS
        switch "--keep-old",
               description: "If the formula specifies a rebuild version, " \
                            "attempt to preserve its value in the generated DSL. " \
                            "When using GitHub Packages, this also appends the manifest to the existing list."
        switch "-n", "--dry-run",
               description: "Print what would be done rather than doing it."
        switch "--no-commit",
               description: "Do not generate a new commit before uploading."
        switch "--warn-on-upload-failure",
               description: "Warn instead of raising an error if the bottle upload fails. " \
                            "Useful for repairing bottle uploads that previously failed."
        switch "--upload-only",
               description: "Skip running `brew bottle` before uploading."
        flag   "--attestation-bundle=",
               description: "Publish the Sigstore attestation bundles in this JSON Lines <file>, as written by " \
                            "`actions/attest`, with the bottles they attest. The upload fails unless every " \
                            "bottle has a valid one. Only supported for GitHub Packages."
        flag   "--committer=",
               description: "Specify a committer name and email in `git`'s standard author format.",
               odisabled:   true
        flag   "--root-url=",
               description: "Use the specified <URL> as the root of the bottle's URL instead of Homebrew's default."
        flag   "--root-url-using=",
               description: "Use the specified download strategy class for downloading the bottle's URL instead of " \
                            "Homebrew's default."

        conflicts "--upload-only", "--no-commit"

        named_args :none

        hide_from_man_page!
      end

      sig { override.void }
      def run
        json_files = bottle_json_files
        odie "No bottle JSON files found in the current working directory" if json_files.blank?

        Utils::GemSetup.install_bundler_gems!(groups: ["pr_upload"])

        bottles_hash = bottles_hash_from_json_files(json_files, args)
        # Before `brew bottle` rewrites a formula, so a flag for another host or an unreadable file changes nothing.
        attestation_bundles = if (attestation_bundle = args.attestation_bundle)
          odie "`--attestation-bundle` is only supported for GitHub Packages!" unless github_packages?(bottles_hash)

          File.readlines(attestation_bundle, chomp: true).reject(&:empty?)
        end
        unbottled_formulae = T.let([], T::Array[String])

        unless args.upload_only?
          bottle_args = ["bottle", "--merge", "--write"]
          bottle_args << "--verbose" if args.verbose?
          bottle_args << "--debug" if args.debug?
          bottle_args << "--keep-old" if args.keep_old?
          bottle_args << "--root-url=#{args.root_url}" if args.root_url
          # A GitHub Packages bottle block is committed below, once it has its `manifest_sha256`.
          bottle_args << "--no-commit" if args.no_commit? || github_packages?(bottles_hash)
          bottle_args << "--root-url-using=#{args.root_url_using}" if args.root_url_using
          bottle_args.push("--", *json_files)

          if args.dry_run?
            dry_run_service = if github_packages?(bottles_hash)
              # GitHub Packages has its own --dry-run handling.
              nil
            elsif github_releases?(bottles_hash)
              "GitHub Releases"
            else
              odie "Service specified by root_url is not recognized"
            end

            if dry_run_service
              puts <<~EOS
                brew #{bottle_args.join " "}
                Upload bottles described by these JSON files to #{dry_run_service}:
                  #{json_files.join("\n  ")}
              EOS
              return
            end
          end

          check_bottled_formulae!(bottles_hash)
          unbottled_formulae = bottles_hash.select do |name, bottle_hash|
            Utils::Bottles.formula_from_bottle_metadata(name, bottle_hash.fetch("formula").fetch("path"))
                          .bottle_specification
                          .checksums
                          .empty?
          end.keys

          Utils::BrewCommand.run!(*bottle_args)

          json_files = bottle_json_files
          if json_files.blank?
            puts "No bottle JSON files after merge, no upload needed"
            return
          end

          # Reload the JSON files (in case `brew bottle --merge` generated
          # `all: $SHA256` bottles)
          bottles_hash = bottles_hash_from_json_files(json_files, args)
        end

        if github_releases?(bottles_hash)
          check_bottle_commits!(bottles_hash)
          github_releases = GitHubReleases.new
          github_releases.upload_bottles(bottles_hash)
        elsif github_packages?(bottles_hash)
          github_packages = GitHubPackages.new
          github_packages.upload_bottles(bottles_hash,
                                         keep_old:            args.keep_old?,
                                         dry_run:             args.dry_run?,
                                         warn_on_error:       args.warn_on_upload_failure?,
                                         attestation_bundles:) do |manifest_sha256s, uploaded_sha256s|
            # A bottle block written for an image that is already uploaded pins the image index found.
            manifest_sha256s = uploaded_sha256s.merge(manifest_sha256s) unless args.upload_only?
            pin_manifests!(bottles_hash, manifest_sha256s, unbottled_formulae)
            check_bottle_commits!(bottles_hash)
          end
        else
          odie "Service specified by root_url is not recognized"
        end
      end
    end

    require_relative "pr_upload/checks"
    require_relative "pr_upload/manifests"
  end
end
