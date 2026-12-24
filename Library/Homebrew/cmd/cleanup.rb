# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "cleanup"

module Homebrew
  module Cmd
    class CleanupCmd < AbstractCommand
      cmd_args do
        days = Homebrew::EnvConfig::ENVS[:HOMEBREW_CLEANUP_MAX_AGE_DAYS]&.dig(:default)
        description <<~EOS
          Remove stale lock files and outdated downloads for all formulae and casks,
          and remove old versions of installed formulae. If arguments are specified,
          only do this for the given formulae and casks. Removes all downloads more than
          #{days} days old. This can be adjusted with `$HOMEBREW_CLEANUP_MAX_AGE_DAYS`.
        EOS
        flag   "--prune=",
               description: "Remove cache files older than <days>, such as downloads and formula " \
                            "and cask files from the API. Use `--prune=all` to remove them " \
                            "regardless of age."
        switch "-n", "--dry-run",
               description: "Show what would be removed without removing anything."
        switch "-s", "--scrub",
               description: "Remove cached downloads, including the latest versions. " \
                            "Keep downloads for installed formulae and casks. " \
                            "Use `--prune=all` to remove those too."
        switch "--prune-prefix",
               description: "Only prune the symlinks and directories from the prefix and remove no other files."

        named_args [:formula, :cask]
      end

      sig { override.void }
      def run
        days = args.prune.presence&.then do |prune|
          case prune
          when /\A\d+\Z/
            prune.to_i
          when "all"
            0
          else
            raise UsageError, "`--prune` expects an integer or `all`."
          end
        end

        cleanup = Cleanup.new(*args.named, dry_run: args.dry_run?, scrub: args.s?, days:)
        if args.prune_prefix?
          cleanup.prune_prefix_symlinks_and_directories
          return
        end

        cleanup.clean!(quiet: args.quiet?, periodic: false)

        unless cleanup.disk_cleanup_size.zero?
          disk_space = Formatter.disk_usage_readable(cleanup.disk_cleanup_size)
          if args.dry_run?
            ohai "This operation would free approximately #{disk_space} of disk space."
          else
            ohai "This operation has freed approximately #{disk_space} of disk space."
          end
        end

        return if cleanup.unremovable_kegs.empty?

        ofail <<~EOS
          Could not remove these old kegs. Make sure you can write to:
            #{cleanup.unremovable_kegs.join "\n  "}
        EOS
      end
    end
  end
end
