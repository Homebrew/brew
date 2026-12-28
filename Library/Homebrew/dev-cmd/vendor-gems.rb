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

          return if args.no_commit?

          ohai "git add vendor/bundle"
          system "git", "add", "vendor/bundle"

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
