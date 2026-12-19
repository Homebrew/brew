# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "fileutils"
require "system_command"
require "tap"

module Homebrew
  module DevCmd
    class TapNew < AbstractCommand
      include FileUtils
      include SystemCommand::Mixin

      cmd_args do
        usage_banner "`tap-new` [<options>] <user>`/`<repo>"
        description <<~EOS
          Generate a new tap with GitHub Actions workflows for testing formulae and casks.
        EOS
        switch "--no-git",
               description: "Don't initialise a Git repository for the tap."
        flag   "--pull-label=",
               description: "Ignored; publishing pull requests is now manually dispatched.",
               odisabled:   true
        flag   "--branch=",
               description: "Initialise a Git repository and set up GitHub Actions workflows with the " \
                            "specified branch name (default: `main`)."
        switch "--github-packages",
               description: "Upload bottles to GitHub Packages, each with a build provenance attestation. " \
                            "This is the default."
        switch "--github-releases",
               description: "Upload bottles to GitHub Releases instead, without an attestation that `brew` " \
                            "can verify."
        switch "--private",
               description: "Generate workflows for a private repository, which attest nothing: `brew` " \
                            "cannot verify the attestations that GitHub signs for a private repository."

        conflicts "--github-packages", "--github-releases"

        named_args :tap, number: 1
      end

      sig { override.void }
      def run
        branch = args.branch || "main"

        tap = args.named.to_taps.fetch(0)
        odie "Invalid tap name '#{tap}'" unless tap.path.to_s.match?(HOMEBREW_TAP_PATH_REGEX)
        odie "Tap is already installed!" if tap.installed?

        titleized_user = tap.user.sub(/\A./, &:upcase)
        titleized_repository = tap.repository.sub(/\A./, &:upcase)
        github_packages = !args.github_releases?
        attestation_bundles = github_packages && !args.private?
        root_url = GitHubPackages.root_url(tap.user, "homebrew-#{tap.repository}") if github_packages

        (tap.path/"Formula").mkpath
        (tap.path/"Casks").mkpath

        readme = <<~MARKDOWN
          # #{titleized_user} #{titleized_repository}

          ## How do I install packages?

          `brew install #{tap}/<package>`

          You can also run `brew tap #{tap}` and then install by name.
          If a formula and a cask share a name, use `brew install --cask` to select the cask.

          Or, in a `brew bundle` `Brewfile`:

          ```ruby
          tap "#{tap}"
          brew "<formula>"
          cask "<cask>"
          ```

          ## Documentation

          `brew help`, `man brew` or check [Homebrew's documentation](https://docs.brew.sh).
        MARKDOWN
        write_path(tap, "README.md", readme)

        dependabot_yml = <<~YAML
          version: 2
          updates:
            - package-ecosystem: github-actions
              directory: "/"
              schedule:
                interval: weekly
              groups:
                github-actions:
                  patterns:
                    - "*"
        YAML

        tests_yml = render_workflow_template(
          "tap-new-tests.yml", branch:, github_packages:, root_url:
        )
        publish_yml = render_workflow_template(
          "tap-new-publish.yml", branch:, github_packages:, attest: !args.private?
        )
        autobump_yml = render_workflow_template(
          "tap-new-autobump.yml", branch:, github_packages:
        )
        (tap.path/".github/workflows").mkpath
        write_path(tap, ".github/dependabot.yml", dependabot_yml)
        write_path(tap, ".github/workflows/tests.yml", tests_yml)
        write_path(tap, ".github/workflows/publish.yml", publish_yml)
        write_path(tap, ".github/workflows/autobump.yml", autobump_yml)
        if attestation_bundles
          # The publish workflow attests every bottle, so `brew` is to refuse one of this tap that has no attestation.
          write_path(tap, Tap::HOMEBREW_TAP_ATTESTATIONS_FILE, "#{JSON.pretty_generate("required" => true)}\n")
        end

        unless args.no_git?
          cd tap.path do
            Utils::Git.set_name_email!
            Utils::Git.setup_gpg!

            SystemCommand.safe_system "git", "init", "--initial-branch=#{branch}"

            system_command!("git", args: ["add", "--all"], print_stdout: true)
            system_command!("git", args: ["commit", "-m", "Create #{tap} tap"], print_stdout: true)
            system_command!("git", args: ["branch", "-m", branch], print_stdout: true)
          end
        end

        publishing_locally = if attestation_bundles
          "Only the workflow attests the bottles, so do not run `brew pr-pull` locally."
        else
          "You can also run `brew pr-pull` locally."
        end
        ohai "Created #{tap}"
        puts <<~EOS
          #{tap.path}

          When a cask-only pull request passes CI, you can merge it directly.
          For formula changes, you can publish the built bottles once CI passes.
          To do so, run the `brew pr-pull` workflow with the pull request number
          and, optionally, the pull request's expected head commit SHA.
          #{publishing_locally}
        EOS
      end

      private

      sig {
        params(
          filename:        String,
          branch:          String,
          github_packages: T::Boolean,
          root_url:        T.nilable(String),
          attest:          T::Boolean,
        ).returns(String)
      }
      def render_workflow_template(filename, branch:, github_packages:, root_url: nil, attest: true)
        workflow = (HOMEBREW_LIBRARY_PATH.parent.parent/".github/workflows"/filename).read
        workflow.sub!("name: tap-new tests template", "name: brew test-bot")
        workflow.sub!("name: tap-new publish template", "name: brew pr-pull")
        workflow.sub!("name: tap-new autobump template", "name: brew bump")
        if filename == "tap-new-tests.yml"
          workflow.sub!("on:\n  workflow_dispatch:\n", <<~YAML)
            on:
              push:
                branches:
                  - #{branch}
              pull_request:
          YAML
        end
        # Pick a random 5 minute block in which to execute the autobump action to avoid peak GitHub loads
        hour = Random.rand(24)
        minute = Random.rand(12) * 5
        workflow.gsub!("this will be changed later and randomised by brew tap-new") do
          "Every day at #{hour}:#{minute} UTC"
        end
        workflow.gsub!("\"1 1 1 1 1\"") { "#{minute} #{hour} * * *" }

        workflow.sub!("    if: github.repository == ''\n", "")
        workflow.gsub!("TAP_NEW_BRANCH") { branch }
        workflow.gsub!("TAP_NEW_ROOT_URL_ARGUMENT") { root_url ? " --root-url=#{root_url}" : "" }
        workflow.gsub!("TAP_NEW_ATTESTATION_BUNDLE_ARGUMENT") do
          (' --attestation-bundle="$ATTESTATION_BUNDLE"' if github_packages && attest).to_s
        end
        { "github-packages" => github_packages, "attestation" => attest }.each do |section, kept|
          next if kept

          workflow.gsub!(/^[ \t]*# tap-new-#{section}-start\n.*?^[ \t]*# tap-new-#{section}-end\n/m, "")
        end
        workflow.gsub!(/^[ \t]*# tap-new-(?:github-packages|attestation)-(?:start|end)\n/, "")
        workflow
      end

      sig { params(tap: Tap, filename: T.any(String, Pathname), content: String).void }
      def write_path(tap, filename, content)
        path = tap.path/filename
        tap.path.mkpath
        odie "#{path} already exists" if path.exist?

        path.write content
      end
    end
  end
end
