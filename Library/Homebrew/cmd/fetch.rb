# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "fetch"
require "api/cask_download"
require "api/formula_bottle"
require "cask/config"
require "cask/download"
require "download_queue"
require "formula_installer"

module Homebrew
  module Cmd
    class FetchCmd < AbstractCommand
      include Fetch

      FETCH_MAX_TRIES = 5

      cmd_args do
        description <<~EOS
          Download a bottle (if available) or source packages for <formula>e
          and binaries for <cask>s. For files, also print SHA-256 checksums.
        EOS
        flag   "--os=",
               description: "Download for `macos`, `linux`, a macOS release name (e.g. `tahoe`) " \
                            "or `all` operating systems."
        flag   "--arch=",
               description: "Download for the given CPU architecture. " \
                            "Use `arm` for ARM64, `intel` for x86-64 or `all` for both."
        switch "--all-platforms",
               description: "Download for every supported operating system and architecture, plus each " \
                            "language for <cask>s, fetching each distinct URL once."
        flag   "--bottle-tag=",
               description: "Download a bottle for the given tag (e.g. `arm64_tahoe`)."
        switch "--HEAD",
               description: "Fetch HEAD version instead of stable version."
        switch "-f", "--force",
               description: "Remove a previously cached version and re-fetch."
        switch "-v", "--verbose",
               description: "Print download locations and show VCS checkout details."
        switch "--retry",
               description: "Retry if downloading fails or re-download if the checksum of a previously cached " \
                            "version no longer matches. Tries at most #{FETCH_MAX_TRIES} times with " \
                            "exponential backoff."
        switch "--deps",
               description: "Also download dependencies for any listed <formula>."
        switch "--test",
               description: "Also download test resources and their patches for each <formula>."
        switch "-s", "--build-from-source",
               description: "Download source packages rather than a bottle."
        switch "--build-bottle",
               description: "Download source packages (for eventual bottling) rather than a bottle."
        switch "--force-bottle",
               description: "Download a bottle if it exists for the current or newest version of macOS, " \
                            "even if it would not be used during installation."
        switch "--formula", "--formulae",
               description: "Treat all named arguments as formulae."
        switch "--cask", "--casks",
               description: "Treat all named arguments as casks."

        conflicts "--build-from-source", "--build-bottle", "--force-bottle", "--bottle-tag"
        conflicts "--cask", "--HEAD"
        conflicts "--cask", "--deps"
        conflicts "--cask", "--test"
        conflicts "--cask", "-s"
        conflicts "--cask", "--build-bottle"
        conflicts "--cask", "--force-bottle"
        conflicts "--cask", "--bottle-tag"
        conflicts "--formula", "--cask"
        conflicts "--os", "--bottle-tag"
        conflicts "--arch", "--bottle-tag"
        conflicts "--all-platforms", "--os"
        conflicts "--all-platforms", "--arch"
        conflicts "--all-platforms", "--bottle-tag"

        named_args [:formula, :cask], min: 1
      end

      sig { override.void }
      def run
        Formulary.enable_factory_cache!
        os_arch_combinations = args.os_arch_combinations

        if enqueue_api_formula_bottles? || enqueue_api_cask_downloads?
          download_queue.fetch(verbose: args.verbose?)
          return
        end

        bucket = if args.deps?
          args.named.to_formulae_and_casks.flat_map do |formula_or_cask|
            case formula_or_cask
            when Formula
              formula = formula_or_cask
              [formula, *formula.recursive_dependencies.map(&:to_formula)]
            else
              formula_or_cask
            end
          end
        elsif args.test?
          args.named.to_formulae
        else
          args.named.to_formulae_and_casks
        end.uniq

        current_os_arch = [SimulateSystem.current_os, SimulateSystem.current_arch]
        fetch_hook_formulae = T.let([], T::Array[Formula])

        puts "Fetching: #{bucket.join(", ")}" if bucket.size > 1
        bucket.each do |formula_or_cask|
          case formula_or_cask
          when Formula
            ref = formula_or_cask.reloadable_ref

            os_arch_combinations.each do |os, arch|
              SimulateSystem.with(os:, arch:) do
                formula = enqueue_formula(ref, os:, arch:)
                fetch_hook_formulae << formula if formula && [os, arch] == current_os_arch
              end
            end
          when Cask::Cask
            cask_downloads(formula_or_cask).each { |download| download_queue.enqueue(download) }
          else
            odie "Invalid formula or cask: #{formula_or_cask}"
          end
        end

        download_queue.fetch(verbose: args.verbose?)

        fetch_hook_formulae.each { |formula| run_fetch_hook(formula) }
      ensure
        download_queue.shutdown
      end
    end

    require_relative "fetch/packages"
    require_relative "fetch/api"
    require_relative "fetch/hooks"
  end
end
