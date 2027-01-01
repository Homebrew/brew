# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "tap"
require "utils/github"

module Homebrew
  module DevCmd
    class PrPublish < AbstractCommand
      cmd_args do
        description <<~EOS
          Publish bottles for a pull request with GitHub Actions.
          Requires write access to the repository.
        EOS
        switch "--autosquash",
               description: "If supported on the target tap, automatically reformat and reword commits " \
                            "to Homebrew's preferred format."
        switch "--warn-on-upload-failure",
               hidden:      true,
               description: "Warn instead of raising an error if the bottle upload fails. " \
                            "Useful for repairing bottle uploads that previously failed."
        flag   "--branch=",
               description: "Branch to use the workflow from (default: `main`)."
        flag   "--message=",
               depends_on:  "--autosquash",
               description: "Message to include when autosquashing revision bumps, deletions and rebuilds."
        flag   "--tap=",
               description: "Target tap repository (default: `homebrew/core`)."
        flag   "--workflow=",
               description: "Target workflow filename (default: `publish-commit-bottles.yml`)."

        named_args :pull_request, min: 1

        hide_from_man_page!
      end

      sig { override.void }
      def run
        tap = Tap.fetch(args.tap || CoreTap.instance.name)
        workflow = args.workflow || "publish-commit-bottles.yml"
        ref = args.branch || "main"

        inputs = { autosquash: args.autosquash? }
        inputs[:message] = args.message if args.message.presence
        inputs[:warn_on_upload_failure] = true if args.warn_on_upload_failure?

        args.named.uniq.each do |arg|
          arg = "#{tap.default_remote}/pull/#{arg}" if arg.to_i.positive?
          url_match = arg.match HOMEBREW_PULL_OR_COMMIT_URL_REGEX
          _, user, repo, issue = *url_match
          odie "Not a GitHub pull request: #{arg}" if !user || !repo || !issue

          pr_inputs = inputs.merge(pull_request: issue)

          if GitHub.pull_request_labels(user, repo, issue).include?("autosquash")
            oh1 "Found `autosquash` label on ##{issue}. Requesting autosquash."
            pr_inputs[:autosquash] = true
          end

          if args.tap.present? && !"#{user}/#{repo}".casecmp?(tap.full_name)
            odie "Pull request URL is for #{user}/#{repo} but `--tap=#{tap.full_name}` was specified!"
          end

          ohai "Dispatching #{tap} pull request ##{issue}"
          GitHub.workflow_dispatch_event(user, repo, workflow, ref, **pr_inputs)
        end
      end
    end
  end
end
