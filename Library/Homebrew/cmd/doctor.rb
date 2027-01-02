# typed: strict
# frozen_string_literal: true

require "utils/profiling"

require "abstract_command"
require "diagnostic"
require "diagnostic/finding"
require "cask/caskroom"
require "json"

module Homebrew
  module Cmd
    class Doctor < AbstractCommand
      cmd_args do
        description <<~EOS
          Check your system for potential problems. Exit with a non-zero status if
          any checks report problems.

          These warnings help Homebrew's maintainers debug issues. If everything is
          working, ignore them and please do not file an issue.
        EOS
        switch "--list-checks",
               description: "List available checks. Pass their names to `brew doctor` to run them individually."
        switch "--json",
               description: "Print a JSON representation.",
               hidden:      true
        switch "-D", "--audit-debug",
               description: "Enable debugging and profiling of checks."

        named_args :diagnostic_check
      end

      sig { override.void }
      def run
        Utils::Profiling.inject_stats!(Diagnostic::Checks, /^check_*/) if args.audit_debug?

        checks = Diagnostic::Checks.new(verbose: args.verbose?)

        if args.list_checks?
          puts checks.all
          return
        end

        if args.no_named?
          slow_checks = %w[
            check_for_broken_symlinks
            check_missing_deps
          ]
          methods = (checks.all - slow_checks) + slow_checks
          methods -= checks.cask_checks unless Cask::Caskroom.any_casks_installed?
        else
          methods = args.named
        end

        finding_collection = []
        first_warning = T.let(true, T::Boolean)
        methods.each do |method|
          $stderr.puts Formatter.headline("Checking #{method}", color: :magenta) if args.debug?
          unless checks.respond_to?(method)
            ofail "Unknown check '#{method}'. Run `brew doctor --list-checks` to see available checks."
            next
          end

          method_findings = Array(checks.public_send(method)).compact
          next if method_findings.empty?

          finding_collection.concat(method_findings)
          Homebrew.failed = true
          next if args.json?

          if first_warning && !args.quiet?
            $stderr.puts <<~EOS
              #{Tty.bold}These warnings help Homebrew's maintainers debug issues.
              If everything is working, ignore them and please do not file an issue.#{Tty.reset}
            EOS
          end

          $stderr.puts
          opoo method_findings.join("\n")
          first_warning = false
        end

        print_findings(finding_collection)
      end

      private

      sig { params(finding_collection: T::Array[Diagnostic::Finding]).void }
      def print_findings(finding_collection)
        tier = Diagnostic::Finding.support_tier(finding_collection.map(&:tier))
        if args.json?
          puts JSON.pretty_generate({ tier:, findings: finding_collection.map(&:to_h) }).gsub(/\[\n\n\s*\]/, "[]")

          return
        end

        return if args.quiet?

        message = Homebrew.failed? ? Diagnostic::Finding.support_tier_message(tier:) : "Your system is ready to brew."
        puts message
      end
    end
  end
end
