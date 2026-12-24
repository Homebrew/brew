# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "formula"
require "install"
require "system_config"
require "stringio"

module Homebrew
  module Cmd
    class GistLogs < AbstractCommand
      include Install

      cmd_args do
        description <<~EOS
          Upload logs for a failed build of <formula> to a new Gist. Presents an
          error message if no logs are found.
        EOS
        switch "--with-hostname",
               description: "Include the hostname in the Gist.",
               odisabled:   true
        switch "-n", "--new-issue",
               description: "Automatically create a new issue in the appropriate GitHub repository " \
                            "after creating the Gist."
        switch "-p", "--private",
               description: "The Gist will be marked private and will not appear in listings but will " \
                            "be accessible with its link."

        named_args :formula, number: 1
      end

      sig { override.void }
      def run
        Install.perform_preinstall_checks_once(all_fatal: true)
        Install.perform_build_from_source_checks(all_fatal: true)
        return unless (name = args.named.downcased_unique_named.first)

        # The installed keg can be HEAD even when the failed build was stable.
        formula = Formulary.resolve(name, spec: (:stable if args.new_issue?), flags: args.flags_only)

        if args.new_issue?
          message = issue_reporting_message(formula:, build_options: formula.logged_build_options)
          odie message if message
        end

        files = load_logs(formula.logs)
        odie "No logs." if files.empty?

        build_time = formula.logs.ctime
        timestamp = build_time.strftime("%Y-%m-%d_%H-%M-%S")

        s = StringIO.new
        SystemConfig.dump_verbose_config s
        # Dummy summary file, asciibetically first, to control display title of gist
        files["# #{formula.name} - #{timestamp}.txt"] = {
          content: <<~EOS,
            Homebrew build logs for #{formula.full_name} on #{OS_VERSION}
            Build date: #{build_time.strftime("%Y-%m-%d %H:%M:%S")}
          EOS
        }
        files["00.config.out"] = { content: s.string }
        files["00.doctor.out"] = { content: Utils.popen_read("#{HOMEBREW_PREFIX}/bin/brew", "doctor", err: :out) }
        unless formula.core_formula?
          tap = <<~EOS
            Formula: #{formula.name}
                Tap: #{formula.tap}
               Path: #{formula.path}
          EOS
          files["00.tap.out"] = { content: tap }
        end

        if GitHub::API.credentials_type == :none
          odie "`brew gist-logs` requires `$HOMEBREW_GITHUB_API_TOKEN` to be set!"
        end

        # Description formatted to work well as page title when viewing gist
        descr = if formula.core_formula?
          "#{formula.name} on #{OS_VERSION} - Homebrew build logs"
        else
          "#{formula.name} (#{formula.full_name}) on #{OS_VERSION} - Homebrew build logs"
        end

        begin
          url = GitHub.create_gist(files, descr, private: args.private?)
        rescue GitHub::API::HTTPNotFoundError
          odie <<~EOS
            Your GitHub API token likely doesn't have the `gist` scope.
            #{GitHub.pat_blurb(GitHub::CREATE_GIST_SCOPES)}
          EOS
        end

        if args.new_issue?
          tap = formula.tap
          odie "Formula #{formula.name} is not associated with a tap!" unless tap
          url = GitHub.create_issue(tap.full_name, "#{formula.name} failed to build on #{OS_VERSION}", url)
        end

        puts url if url
      end
    end

    require_relative "gist_logs/logs"
  end
end
