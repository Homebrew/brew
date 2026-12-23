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

        HOMEBREW_LIBRARY_PATH.cd do
          if update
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
            repository_root = "../.."
            srb_exec << "--no-config" << "--dir" << repository_root
            # TODO: use `Pathname#each_line(chomp: true)` once Sorbet includes
            # https://github.com/sorbet/sorbet/pull/11086.
            File.foreach("sorbet/config", chomp: true) do |flag|
              next if flag.start_with?("--dir")

              srb_exec << flag.sub("--ignore=/", "--ignore=/Library/Homebrew/")
            end
            # `.watchmanconfig` lists the directories outside `Library/Homebrew` and `.github/scripts`
            # except `Library/Taps`: Watchman's `watch-project` resolves taps to this watch, so it must
            # not hide them.
            ignored_dirs = JSON.parse(File.read("#{repository_root}/.watchmanconfig")).fetch("ignore_dirs")
            [".git", "Library/Taps", *ignored_dirs].each { |dir| srb_exec << "--ignore" << "/#{dir}" }
          else
            # Sorbet's LSP mode allows only one input directory.
            cd("sorbet") { srb_exec << "--dir" << "../../.github/scripts" }
          end

          srb_exec += ["--ignore", args.ignore] if args.ignore.present?
          if args.file.present? || args.dir.present? || (tap_dirs = args.named.to_paths(only: :tap)).present?
            cd("sorbet") do
              path = if (file = args.file.presence)
                srb_exec << "--file"
                Pathname(file)
              elsif (dir = args.dir.presence)
                srb_exec << "--dir"
                Pathname(dir)
              end
              if path
                srb_exec << if path.absolute?
                  path.to_path
                else
                  "../#{path}"
                end
              end
              tap_dirs&.each do |tap_dir|
                srb_exec += ["--dir", tap_dir.to_s]
              end
            end
          end
          success = system(*srb_exec)
          return if success

          $stderr.puts "Check #{Formatter.url("https://docs.brew.sh/Typechecking")} for " \
                       "more information on how to resolve these errors."
          Homebrew.failed = true
        end
      end

      sig { params(path: T.any(String, Pathname)).void }
      def trim_rubocop_rbi(path: HOMEBREW_LIBRARY_PATH/"sorbet/rbi/gems/rubocop@*.rbi")
        rbi_file = Dir.glob(path).first
        return unless rbi_file.present?
        return unless (rbi_path = Pathname.new(rbi_file)).exist?

        require "prism"
        original_content = rbi_path.read
        parsed = Prism.parse(original_content)
        return unless parsed.success?

        allowlist = %w[
          CopHelper
          Parser::Source
          RuboCop::AST::Node
          RuboCop::AST::NodePattern
          RuboCop::AST::ProcessedSource
          RuboCop::CLI
          RuboCop::Config
          RuboCop::Cop::AllowedPattern
          RuboCop::Cop::AllowedMethods
          RuboCop::Cop::AutoCorrector
          RuboCop::Cop::AutocorrectLogic
          RuboCop::Cop::Base
          RuboCop::Cop::CommentsHelp
          RuboCop::Cop::ConfigurableFormatting
          RuboCop::Cop::ConfigurableNaming
          RuboCop::Cop::Corrector
          RuboCop::Cop::IgnoredMethods
          RuboCop::Cop::IgnoredNode
          RuboCop::Cop::IgnoredPattern
          RuboCop::Cop::LazyLoader
          RuboCop::Cop::MethodComplexity
          RuboCop::Cop::MethodPreference
          RuboCop::Cop::Metrics::BlockNesting
          RuboCop::Cop::Metrics::CyclomaticComplexity
          RuboCop::Cop::Metrics::PerceivedComplexity
          RuboCop::Cop::Metrics::Utils
          RuboCop::Cop::Offense
          RuboCop::Cop::ProjectIndexHelp
          RuboCop::Cop::RangeHelp
          RuboCop::Cop::Registry
          RuboCop::Cop::Util
          RuboCop::DirectiveComment
          RuboCop::Error
          RuboCop::ExcludeLimit
          RuboCop::Ext::Comment
          RuboCop::Ext::ProcessedSource
          RuboCop::Ext::Range
          RuboCop::FileFinder
          RuboCop::Formatter::TextUtil
          RuboCop::Formatter::PathUtil
          RuboCop::Options
          RuboCop::ResultCache
          RuboCop::RSpec::ExpectOffense
          RuboCop::Runner
          RuboCop::TargetFinder
          RuboCop::Version
        ].freeze

        nodes_to_keep = Set.new

        parsed.value.statements.body.each do |node|
          case node
          when Prism::ModuleNode, Prism::ClassNode
            constant_path = node.constant_path
            full_name = if constant_path.is_a?(Prism::ConstantReadNode)
              constant_path.name.to_s
            elsif constant_path.is_a?(Prism::ConstantPathNode)
              extract_constant_path_parts(constant_path).join("::")
            else
              ""
            end
            # Keep if it's in our allowlist or is a top-level essential node.
            nodes_to_keep << node if full_name.blank? || allowlist.any? { |name| full_name.start_with?(name) }
          when Prism::ConstantWriteNode # Keep essential constants.
            nodes_to_keep << node if node.name.to_s.match?(/^[[:digit:][:upper:]_]+$/)
          else # Keep other top-level nodes (comments, etc.)
            nodes_to_keep << node
          end
        end

        new_content = generate_trimmed_rbi(original_content, nodes_to_keep, parsed)
        rbi_path.write(new_content)
      end

      private

      sig { params(constant_path: T.any(Prism::ConstantPathNode, Prism::Node)).returns(T::Array[String]) }
      def extract_constant_path_parts(constant_path)
        parts = []
        current = T.let(constant_path, T.nilable(Prism::Node))

        while current
          case current
          when Prism::ConstantPathNode
            parts.unshift(current.name.to_s)
            current = current.parent
          when Prism::ConstantReadNode
            parts.unshift(current.name.to_s)
            break
          else
            break
          end
        end

        parts
      end

      sig {
        params(
          original_content: String,
          nodes_to_keep:    T::Set[Prism::Node],
          parsed:           Prism::ParseResult,
        ).returns(String)
      }
      def generate_trimmed_rbi(original_content, nodes_to_keep, parsed)
        lines = original_content.lines
        output_lines = []

        first_node = parsed.value.statements.body.first
        if first_node
          first_line = first_node.location.start_line - 1
          (0...first_line).each { |i| output_lines << lines[i] if lines[i] }
        end

        parsed.value.statements.body.each do |node|
          next unless nodes_to_keep.include?(node)

          start_line = node.location.start_line - 1
          end_line = node.location.end_line - 1

          (start_line..end_line).each { |i| output_lines << lines[i] if lines[i] }
          output_lines << "\n"
        end

        header = <<~EOS.chomp
          # typed: true

          # This file is autogenerated. Do not edit it by hand.
          # To regenerate, run `brew typecheck --update rubocop`.
        EOS

        return header if output_lines.empty?

        output_lines.join
      end
    end
  end
end
