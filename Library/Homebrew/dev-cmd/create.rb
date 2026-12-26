# typed: strict
# frozen_string_literal: true

require "api/env"
require "utils/editor"

require "formula"
require "formula_creator"
require "missing_formula"
require "cask/appcast"
require "cask/cache"
require "cask/cask_loader"
require "cask/token_generator"
require "downloadable"
require "unpack_strategy"

module Homebrew
  module DevCmd
    class Create < AbstractCommand
      cmd_args do
        description <<~EOS
          Generate a formula or, with `--cask`, a cask for the downloadable file at <URL>
          and open it in the editor. Homebrew will attempt to automatically derive the
          formula name and version, but if it fails, you'll have to make your own template.
          The `wget` formula serves as a simple example. For the complete API, see:
          <https://docs.brew.sh/rubydoc/Formula>
        EOS
        switch "--autotools",
               description: "Create a basic template for an Autotools-style build."
        switch "--cabal",
               description: "Create a basic template for a Cabal build."
        switch "--cask",
               description: "Create a basic template for a cask."
        switch "--cmake",
               description: "Create a basic template for a CMake-style build."
        switch "--crystal",
               description: "Create a basic template for a Crystal build."
        switch "--go",
               description: "Create a basic template for a Go build."
        switch "--meson",
               description: "Create a basic template for a Meson-style build."
        switch "--node",
               description: "Create a basic template for a Node build."
        switch "--perl",
               description: "Create a basic template for a Perl build."
        switch "--python",
               description: "Create a basic template for a Python build."
        switch "--ruby",
               description: "Create a basic template for a Ruby build."
        switch "--rust",
               description: "Create a basic template for a Rust build."
        switch "--zig",
               description: "Create a basic template for a Zig build."
        switch "--no-fetch",
               description: "Homebrew will not download <URL> to the cache and will thus not add its SHA-256 " \
                            "to the formula for you, nor will it check the GitHub API for GitHub projects " \
                            "(to fill out its description and homepage)."
        switch "--HEAD",
               description: "Indicate that <URL> points to the package's repository rather than a file."
        flag   "--set-name=",
               description: "Explicitly set the <name> of the new formula or cask."
        flag   "--set-version=",
               description: "Explicitly set the <version> of the new formula or cask."
        flag   "--set-license=",
               description: "Explicitly set the <license> of the new formula."
        flag   "--tap=",
               description: "Generate the new formula within the given tap, specified as <user>`/`<repo>."
        switch "-f", "--force",
               description: "Ignore errors for disallowed formula names and names that shadow aliases."

        conflicts "--autotools", "--cabal", "--cmake", "--crystal", "--go", "--meson", "--node",
                  "--perl", "--python", "--ruby", "--rust", "--zig", "--cask"
        conflicts "--cask", "--HEAD"
        conflicts "--cask", "--set-license"

        named_args :url, number: 1
      end

      # Scan the app, from the download or an installed copy, for an appcast
      # to prefill the `livecheck` block.
      sig { params(app: Pathname).returns(T.nilable(Cask::Appcast::Result)) }
      def find_appcast_for(app)
        return unless app.directory?

        appcast = Cask::Appcast.find(app)
        ohai "Found #{appcast.strategy.inspect} appcast: #{appcast.url}" if appcast
        appcast
      end

      # Unpack the download to find the app it installs, relative to the
      # unpacked download, and that app's appcast. This only prefills the
      # template, so don't guess between the apps in a suite and warn rather
      # than fail if the download can't be unpacked.
      sig { params(download: Pathname).returns(T.nilable([Pathname, T.nilable(Cask::Appcast::Result)])) }
      def find_app_in(download)
        Dir.mktmpdir("brew-create", HOMEBREW_TEMP) do |dir|
          unpack_dir = Pathname(dir)
          UnpackStrategy.detect(download, merge_xattrs: true).extract_nestedly(to: unpack_dir)

          shallowest_apps = unpack_dir.glob("**/*.app")
                                      .group_by { |app| app.each_filename.count }
                                      .min_by(&:first)
                                      &.last
          next unless shallowest_apps&.one?

          shallowest_app = shallowest_apps.fetch(0)
          [shallowest_app.relative_path_from(unpack_dir), find_appcast_for(shallowest_app)]
        end
      rescue => e
        opoo "Unable to unpack the download to find its app."
        odebug e.message
        nil
      end

      # Scan for files left by an already-installed copy of the app to prefill
      # the `zap` stanza.
      sig { params(app: Pathname).returns(T.nilable(String)) }
      def generate_zap_for(app)
        return unless app.directory?

        Utils.popen_read_text(HOMEBREW_BREW_FILE, "generate-zap", "--name", app.basename(".app").to_s, err: :err)
             .slice(/^zap (?:trash|delete):.*/m)
             &.chomp
      end

      private

      sig { returns(T.nilable(String)) }
      def __gets
        $stdin.gets&.presence&.chomp
      end
    end

    require_relative "create/creation"
  end
end
