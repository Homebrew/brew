# typed: strict
# frozen_string_literal: true

require "abstract_command"

module Homebrew
  module Cmd
    class TapInfo < AbstractCommand
      cmd_args do
        description <<~EOS
          Show detailed information about one or more <tap>s.
          If no <tap> names are provided, display brief statistics for all installed taps.
        EOS
        switch "--installed",
               description: "Show information on each installed tap."
        flag   "--json",
               description: "Print a JSON representation of <tap>. Currently the default and only accepted " \
                            "value for <version> is `v1`. See the docs for examples of using the JSON " \
                            "output: <https://docs.brew.sh/Querying-Brew>"

        named_args :tap
      end

      sig { override.void }
      def run
        require "tap"

        taps = if args.installed?
          Tap.installed
        else
          args.named.to_taps
        end

        if args.json
          raise UsageError, "invalid JSON version: #{args.json}" unless ["v1", true].include? args.json

          print_tap_json(taps.sort_by(&:to_s))
        else
          print_tap_info(taps.sort_by(&:to_s))
        end
      end

      sig { params(taps: T::Array[Tap]).void }
      def print_tap_info(taps)
        if taps.none?
          # Tap#private? queries the GitHub API for each non-core tap.
          tap_stats = Utils.parallel_map(Tap.installed) do |tap|
            [tap.formula_files.size, tap.command_files.size, tap.private?]
          end
          tap_count = tap_stats.count
          formula_count = tap_stats.sum(&:first)
          command_count = tap_stats.sum { |_, command_files_count, _| command_files_count }
          private_count = tap_stats.count { |_, _, private_tap| private_tap }
          info = Utils.pluralize("tap", tap_count, include_count: true)
          info += ", #{private_count} private"
          formula_count_label = Utils.pluralize("formula", formula_count, include_count: true)
          info += ", #{formula_count_label}"
          command_count_label = Utils.pluralize("command", command_count, include_count: true)
          info += ", #{command_count_label}"
          info += ", #{HOMEBREW_TAP_DIRECTORY.dup.abv}" if HOMEBREW_TAP_DIRECTORY.directory?
          puts info

          return
        end

        taps.each_with_index do |tap, i|
          puts unless i.zero?
          unless tap.installed?
            Homebrew.failed = true
            puts "#{tap}: Not installed"
            next
          end

          puts "#{tap}: Installed"
          if Homebrew::EnvConfig.require_tap_trust?
            require "trust"
            puts(Homebrew::Trust.trusted_tap?(tap) ? "Trusted" : "Untrusted")
          end
          contents = tap.contents
          puts(contents.blank? ? "No commands/casks/formulae" : contents.join(", "))
          puts "Private" if tap.private?
          puts "#{tap.path} (#{tap.path.abv})"
          remote = tap.remote.presence || "N/A"
          puts "From: #{remote}"
          puts "origin: #{tap.remote}" if tap.remote != tap.default_remote
          head = tap.git_head || "(none)"
          puts "HEAD: #{head}"
          last_commit = tap.git_last_commit || "never"
          puts "last commit: #{last_commit}"
          branch = tap.git_branch || "(none)"
          puts "branch: #{branch}" if %w[main master].exclude?(branch)
          print_tap_listings(tap)
        end
      end

      sig { params(taps: T::Array[Tap]).void }
      def print_tap_json(taps)
        # Tap#to_hash shells out to Git and queries the GitHub API.
        hashes = Utils.parallel_map(taps, &:to_hash)

        puts JSON.pretty_generate(hashes)
      end
    end

    require_relative "tap_info/listings"
  end
end
