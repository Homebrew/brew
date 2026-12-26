# typed: strict
# frozen_string_literal: true

require "utils/browser"

require "abstract_command"
require "bump"
require "bump_version_parser"
require "cask"
require "cask/download"
require "livecheck/livecheck"
require "livecheck/livecheck_version"
require "utils/tar"

module Homebrew
  module DevCmd
    class BumpCaskPr < AbstractCommand
      cmd_args do
        description <<~EOS
          Create a pull request to update <cask> with a new version.

          A best effort to determine the <SHA-256> will be made if the value is not
          supplied by the user.
        EOS
        switch "-n", "--dry-run",
               description: "Print what would be done rather than doing it."
        flag   "--write-pr-to=",
               description: "Write the proposed cask changes and pull request details as JSON in <directory> " \
                            "for publication in a separate step."
        switch "--write-only",
               description: "Make the expected file modifications without taking any Git actions."
        switch "--commit",
               depends_on:  "--write-only",
               description: "When passed with `--write-only`, generate a new commit after writing changes " \
                            "to the cask file."
        switch "--no-audit",
               description: "Don't run `brew audit` before opening the PR."
        switch "--no-style",
               description: "Don't run `brew style --fix` before opening the PR."
        switch "--no-browse",
               description: "Print the pull request URL instead of opening in a browser."
        switch "--no-fork",
               description: "Don't try to fork the repository."
        flag   "--version=",
               description: "Specify the new <version> for the cask."
        flag   "--version-arm=",
               description: "Specify the new cask <version> for macOS on ARM."
        flag   "--version-intel=",
               description: "Specify the new cask <version> for macOS on Intel."
        flag   "--version-linux-arm=",
               description: "Specify the new cask <version> for Linux on ARM."
        flag   "--version-linux-intel=",
               description: "Specify the new cask <version> for Linux on Intel."
        flag   "--message=",
               description: "Prepend <message> to the default pull request message."
        flag   "--url=",
               description: "Specify the <URL> for the new download."
        flag   "--sha256=",
               description: "Specify the <SHA-256> checksum of the new download."
        flag   "--fork-org=",
               description: "Use the specified GitHub organisation for forking."

        conflicts "--dry-run", "--write-pr-to="
        conflicts "--write-only", "--write-pr-to="
        conflicts "--dry-run", "--write"
        conflicts "--version", "--version-arm"
        conflicts "--version", "--version-intel"
        conflicts "--version", "--version-linux-arm"
        conflicts "--version", "--version-linux-intel"

        named_args :cask, number: 1, without_api: true
      end

      sig { returns(T.nilable(URI::Generic)) }
      def new_download_url
        url = args.url
        return if url.nil?
        raise UsageError, "`--url` must not be empty." if url.blank?

        URI(url)
      rescue URI::InvalidURIError
        raise UsageError, "`--url` is not valid."
      end
    end

    require_relative "bump_cask_pr/bump"
    require_relative "bump_cask_pr/version"
    require_relative "bump_cask_pr/tag"
    require_relative "bump_cask_pr/systems"
    require_relative "bump_cask_pr/checks"
  end
end
