# typed: strict
# frozen_string_literal: true

require "system_command"

require "abstract_command"
require "fileutils"
require "json"

module Homebrew
  module DevCmd
    class Typecheck < AbstractCommand
      include FileUtils

      cmd_args do
        description <<~EOS
          Check for typechecking errors using Sorbet.
        EOS
        switch "--fix",
               description: "Automatically fix type errors."
        switch "-q", "--quiet",
               description: "Silence all non-critical errors."
        switch "--update",
               description: "Update RBI files."
        switch "--update-all",
               description: "Update all RBI files rather than just updated gems."
        switch "--suggest-typed",
               depends_on:  "--update",
               description: "Try upgrading `typed` sigils."
        switch "--lsp",
               description: "Start the Sorbet LSP server."
        flag   "--dir=",
               description: "Typecheck all files in a specific directory."
        flag   "--file=",
               description: "Typecheck a single file."
        flag   "--ignore=",
               description: "Ignores input files that contain the given string " \
                            "in their paths (relative to the input path passed to Sorbet)."

        conflicts "--dir", "--file"
        conflicts "--lsp", "--update"
        conflicts "--lsp", "--update-all"
        conflicts "--lsp", "--fix"

        named_args :tap
      end

      sig { override.void }
      def run
        if (args.dir.present? || args.file.present?) && args.named.present?
          raise UsageError, "Cannot use `--dir` or `--file` when specifying a tap."
        elsif args.fix? && args.named.present?
          raise UsageError, "Cannot use `--fix` when specifying a tap."
        end

        update = args.update? || args.update_all?
        groups = update ? Utils::GemSetup.valid_gem_groups : ["typecheck"]
        Utils::GemSetup.install_bundler_gems!(groups:)

        if update
          HOMEBREW_LIBRARY_PATH.cd do
            workers = args.debug? ? ["--workers=1"] : []
            SystemCommand.safe_system "bundle", "exec", "tapioca", "annotations"
            # Compilers read the signatures of methods, which are discarded unless runtime typechecking is enabled.
            env = { "HOMEBREW_SORBET_RUNTIME" => "1" }
            SystemCommand.safe_system("bundle", "exec", "tapioca", "dsl", args: workers, env:)
            # Prefer adding args here: Library/Homebrew/sorbet/tapioca/config.yml
            tapioca_args = args.update_all? ? ["--all"] : []

            ohai "Updating Tapioca RBI files..."
            SystemCommand.safe_system "bundle", "exec", "tapioca", "gem", args: tapioca_args

            ohai "Trimming RuboCop RBI because by default it's massive..."
            trim_rubocop_rbi

            if args.suggest_typed?
              ohai "Checking if we can bump Sorbet `typed` sigils..."
              # --sorbet needed because of https://github.com/Shopify/spoom/issues/488
              #
              # Use the native sorbet binary directly to avoid Ruby version conflicts.
              # spoom's exec uses Bundler.with_unbundled_env which can cause `#!/usr/bin/env ruby`
              # scripts to use the wrong Ruby version (e.g., system Ruby 2.6 on macOS).
              sorbet_path = Gem::Specification.find_by_name("sorbet-static").full_gem_path
              sorbet_bin = File.join(sorbet_path, "libexec", "sorbet")
              system "bundle", "exec", "spoom", "srb", "bump", "--from", "false", "--to", "true",
                     "--sorbet", sorbet_bin
              system "bundle", "exec", "spoom", "srb", "bump", "--from", "true", "--to", "strict",
                     "--sorbet", sorbet_bin
            end
          end
          return
        end

        srb_exec = %w[bundle exec srb tc]

        srb_exec << "--quiet" if args.quiet?

        if args.fix?
          # Auto-correcting method names is almost always wrong.
          srb_exec << "--suppress-error-code" << "7003"

          # Prism's autocorrects are a work in progress, e.g. https://github.com/sorbet/sorbet/issues/11006
          srb_exec << "--parser" << "original"

          srb_exec << "--autocorrect"
        end

        if args.lsp?
          srb_exec << "--lsp"
          if (watchman = which("watchman", ORIGINAL_PATHS))
            srb_exec << "--watchman-path" << watchman.to_s
          else
            srb_exec << "--disable-watchman"
          end
          # Sorbet's LSP builds URIs from paths relative to its input directory, so use the
          # editor's workspace (the repository root) and ignore everything we don't typecheck.
          repo_root = "../.."
          srb_exec << "--no-config" << "--dir" << repo_root
          # TODO: use `Pathname#each_line(chomp: true)` once Sorbet includes
          # https://github.com/sorbet/sorbet/pull/11086.
          File.foreach(HOMEBREW_LIBRARY_PATH/"sorbet/config", chomp: true) do |flag|
            next if flag.start_with?("--dir")

            srb_exec << flag.sub("--ignore=/", "--ignore=/Library/Homebrew/")
          end
          # `.watchmanconfig` lists the directories outside `Library/Homebrew` except `Library/Taps`:
          # Watchman's `watch-project` resolves taps to this watch, so it must not hide them.
          ignored_dirs = JSON.parse((HOMEBREW_LIBRARY_PATH/repo_root/".watchmanconfig").read).fetch("ignore_dirs")
          [".git", "Library/Taps", *ignored_dirs].each { |dir| srb_exec << "--ignore" << "/#{dir}" }
        end

        HOMEBREW_LIBRARY_PATH.cd do
          ignore = args.ignore
          srb_exec.push("--ignore", ignore) if ignore.present?
          if (path = args.file.presence || args.dir.presence)
            srb_exec << (args.file.present? ? "--file" : "--dir")
            path = "../#{path}" unless Pathname(path).absolute?
            srb_exec << path
          else
            args.named.to_paths(only: :tap).each { |tap_dir| srb_exec << "--dir" << tap_dir.to_s }
          end
          success = system(*srb_exec)
          return if success

          $stderr.puts "Check #{Formatter.url("https://docs.brew.sh/Typechecking")} for " \
                       "more information on how to resolve these errors."
          Homebrew.failed = true
        end
      end
    end

    require_relative "typecheck/rubocop"
  end
end
