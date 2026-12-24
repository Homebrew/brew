# typed: strict
# frozen_string_literal: true

require "system_command"

require "abstract_command"
require "utils/git"
require "utils/inreplace"
require "fileutils"
require "utils/github"

module Homebrew
  module DevCmd
    class VendorGems < AbstractCommand
      cmd_args do
        description <<~EOS
          Install and commit Homebrew's vendored gems.
        EOS
        comma_array "--update",
                    description: "Update the specified list of vendored gems to the latest version."
        switch "--no-commit",
               description: "Do not generate a new commit upon completion."
        switch "--non-bundler-gems",
               description: "Update vendored gems that aren't using Bundler.",
               hidden:      true

        named_args :none
      end

      sig { override.void }
      def run
        Utils::GemSetup.setup_gem_environment!
        ENV["PATH"] = (ENV.fetch("PATH").split(":") | ENV.fetch("HOMEBREW_PATH", "").split(":")).join(":")
        ENV["BUNDLE_WITH"] = Utils::GemSetup.valid_gem_groups.join(":")

        if GitHub::Actions.env_set?
          # Bundler needs safe parent directories when reinstalling gems and native extensions.
          spec = Gem::Specification.new
          [spec.gems_dir, spec.extensions_dir].each do |dir|
            FileUtils.mkdir_p(dir)
            if File.world_writable?(dir) && !File.sticky?(dir)
              SystemCommand.run! "chmod", args: ["+t", dir], sudo: nil
            end
          end
        end

        ohai "cd #{HOMEBREW_LIBRARY_PATH}"
        HOMEBREW_LIBRARY_PATH.cd do
          if args.update
            run_bundle "update", *args.update
            unless args.no_commit?
              ohai "git add Gemfile.lock"
              system "git", "add", "Gemfile.lock"
            end
          end

          install_standalone_bundle
          run_bundle "pristine"
          run_bundle "clean"
          system "git", "add", "Gemfile.lock" unless args.no_commit?

          unpack_standalone_gem("mechanize") if args.non_bundler_gems?
          return if args.no_commit?

          ohai "git add vendor"
          system "git", "add", "vendor"

          Utils::Git.set_name_email!
          Utils::Git.setup_gpg!

          ohai "git commit"
          system "git", "commit", "--message", "brew vendor-gems: commit updates."
        end
      end

      private

      sig { void }
      def install_standalone_bundle
        standalone_groups = ["default", *Utils::GemSetup.valid_gem_groups]
        run_bundle "install", "--standalone", *standalone_groups
        Utils::Inreplace.inreplace "vendor/bundle/bundler/setup.rb",
                                   "/extensions/#{Gem::Platform.local}/", "/extensions/\#{Gem::Platform.local}/"

        require "bundler"
        definition = Bundler::Definition.build(Bundler.default_gemfile, Bundler.default_lockfile, false)
        # Bundler ships with Ruby, outside the directory hashed by Bootsnap.
        core_gem_names = definition.specs_for([:default])
                                   .filter_map { |spec| spec.name if spec.name != "bundler" }
                                   .sort
        bootsnap_gem_names = Homebrew::Bootsnap.core_gem_names.sort
        return if core_gem_names == bootsnap_gem_names

        raise <<~EOS
          Bootsnap core gem list is out of date.
          Expected: #{core_gem_names.join(", ")}
          Actual: #{bootsnap_gem_names.join(", ")}
        EOS
      end

      sig { params(gem: String).void }
      def unpack_standalone_gem(gem)
        require "formula"
        require "rubygems/package"

        version, checksum = File.read("Gemfile.lock")
                                .match(/^  #{Regexp.escape(gem)} \(([\w.-]+)\) sha256=(\h{64})$/)
                                &.captures
        raise "Missing checksum for #{gem} in Gemfile.lock" if version.nil? || checksum.nil?

        name = "#{gem}-#{version}"
        resource = Resource.new(gem)
        resource.url "https://rubygems.org/gems/#{name}.gem"
        resource.sha256 checksum
        package = Gem::Package.new(resource.fetch.to_s)

        (HOMEBREW_LIBRARY_PATH/"vendor/gems").cd do
          Pathname.glob("#{gem}-*/").each { |path| FileUtils.rm_r(path) }
          package.extract_files(name)

          # We cannot use `#ln_sf` here because that has unintended consequences when
          # the symlink we want to create exists and points to an existing directory.
          FileUtils.rm_f gem
          FileUtils.ln_s "#{name}/", gem
        end
      end

      sig { params(args: String).void }
      def run_bundle(*args)
        if args.first == "install"
          ohai "bundle #{args.join(" ")}"
        else
          ohai "bundle #{args.first}"
        end
        SystemCommand.safe_system "bundle", args:
      end
    end
  end
end
