# typed: strict
# frozen_string_literal: true

require "system_command"

require "abstract_command"
require "fileutils"

module Homebrew
  module Cmd
    class Prefix < AbstractCommand
      include FileUtils

      UNBREWED_EXCLUDE_FILES = %w[.DS_Store].freeze
      UNBREWED_EXCLUDE_PATHS = %w[
        */.keepme
        .github/*
        bin/brew
        completions/zsh/_brew
        docs/*
        lib/gdk-pixbuf-2.0/*
        lib/gio/*
        lib/node_modules/*
        lib/python[23].[0-9]/*
        lib/python3.[0-9][0-9]/*
        lib/pypy/*
        lib/pypy3/*
        lib/ruby/gems/[12].*
        lib/ruby/site_ruby/[12].*
        lib/ruby/vendor_ruby/[12].*
        manpages/brew.1
        share/pypy/*
        share/pypy3/*
        share/info/dir
        share/man/whatis
        share/mime/*
        texlive/*
      ].freeze

      sig { override.returns(String) }
      def self.command_name = "--prefix"

      cmd_args do
        description <<~EOS
          Display Homebrew's install path. *Default:*

            - macOS ARM: `#{HOMEBREW_MACOS_ARM_DEFAULT_PREFIX}`
            - macOS Intel: `#{HOMEBREW_DEFAULT_PREFIX}`
            - Linux: `#{HOMEBREW_LINUX_DEFAULT_PREFIX}`

          If <formula> is provided, display the location where <formula> is or would be installed.

          When invoked with `sudo`, this command trusts the Homebrew prefix owner
          to run arbitrary code as root: they can modify `brew` itself and the code
          it loads. Only use `sudo` if you trust the prefix owner.
        EOS
        switch "--unbrewed",
               description: "List files in Homebrew's prefix not installed by Homebrew."
        switch "--installed",
               description: "Outputs nothing and returns a failing status code if <formula> is not installed."

        conflicts "--unbrewed", "--installed"

        named_args :formula
      end

      sig { override.void }
      def run
        raise UsageError, "`--installed` requires a formula argument." if args.installed? && args.no_named?

        if args.unbrewed?
          raise UsageError, "`--unbrewed` does not take a formula argument." unless args.no_named?

          dirs  = HOMEBREW_PREFIX.subdirs.map { |dir| dir.basename.to_s }
          dirs -= %w[Library Cellar Caskroom .git]

          # Exclude cache, logs and repository, if they are located under the prefix.
          [HOMEBREW_CACHE, HOMEBREW_LOGS, HOMEBREW_REPOSITORY].each do |dir|
            dirs.delete dir.relative_path_from(HOMEBREW_PREFIX).to_s
          end
          dirs.delete "etc"
          dirs.delete "var"

          arguments = dirs.sort + %w[-type f (]
          arguments.concat UNBREWED_EXCLUDE_FILES.flat_map { |f| %W[! -name #{f}] }
          arguments.concat UNBREWED_EXCLUDE_PATHS.flat_map { |d| %W[! -path #{d}] }
          arguments.push ")"

          cd(HOMEBREW_PREFIX) { SystemCommand.safe_system("find", args: arguments) }
        elsif args.no_named?
          puts HOMEBREW_PREFIX
        else
          formulae = args.named.to_resolved_formulae
          prefixes = formula_prefixes(formulae)
          puts prefixes
          if args.installed?
            missing_formulae = formulae.reject(&:optlinked?)
                                       .map(&:name)
            return if missing_formulae.blank?

            raise NotAKegError, <<~EOS
              The following formulae are not installed:
              #{missing_formulae.join(" ")}
            EOS
          end
        end
      end

      private

      sig { params(formulae: T::Array[Formula]).returns(T::Array[Pathname]) }
      def formula_prefixes(formulae)
        formulae.filter_map do |f|
          next nil if args.installed? && !f.opt_prefix.exist?

          # this case will be short-circuited by brew.sh logic for a single formula
          f.opt_prefix
        end
      end
    end
  end
end
