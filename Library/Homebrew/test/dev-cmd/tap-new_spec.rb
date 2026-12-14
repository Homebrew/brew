# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/tap-new"
require "yaml"

RSpec.describe Homebrew::DevCmd::TapNew do
  it_behaves_like "parseable arguments"

  it "keeps the registry token with the selected formulae in a GitHub Packages tap" do
    tap = Tap.fetch("homebrew", "packages")
    described_class.new(["--no-git", "--github-packages", tap.name]).run
    steps = YAML.load_file(tap.path/".github/workflows/tests.yml").fetch("jobs").fetch("test-bot").fetch("steps")

    expect(steps.filter_map { |step| step["run"] if step.dig("env", "HOMEBREW_DOCKER_REGISTRY_TOKEN") })
      .to contain_exactly(a_string_including("--only-formulae --root-url=", '--testing-formulae="$TESTING_FORMULAE"'))
  ensure
    FileUtils.rm_rf(tap.path) if tap
  end

  sig { params(workflow: String, required: T::Array[String], forbidden: T::Array[String]).void }
  def expect_workflow(workflow, required:, forbidden:)
    expect(workflow).to include(*required)
    expect(workflow).not_to include(*forbidden)
  end

  it "initializes a new tap with a README file and GitHub Actions CI", :aggregate_failures, :integration_test do
    ENV["HOMEBREW_GIT_NAME"] = "Homebrew Test"
    ENV["HOMEBREW_GIT_EMAIL"] = "test@example.com"

    expect { brew "tap-new", "--verbose", "homebrew/foo" }
      .to be_a_success
      .and output(%r{homebrew/foo}).to_stdout
      .and not_to_output.to_stderr

    tap = Tap.fetch("homebrew", "foo")
    expect((tap.path/"README.md").read).to include(
      "## How do I install packages?", "brew install homebrew/foo/<package>"
    )
    expect(Utils.safe_popen_read("git", "-C", tap.path, "log", "-1", "--format=%s"))
      .to eq("Create homebrew/foo tap\n")

    workflows = tap.path/".github/workflows"
    tests_yml = (workflows/"tests.yml").read
    publish_yml = (workflows/"publish.yml").read
    autobump_yml = (workflows/"autobump.yml").read
    [(tap.path/".github/dependabot.yml").read, tests_yml, publish_yml, autobump_yml].each { YAML.parse(it) }

    expect_workflow(tests_yml, required: [
      "brew test-bot --only-packages-detect", "brew test-bot --only-casks",
      '--testing-formulae="$TESTING_FORMULAE"', '--testing-casks="$TESTING_CASKS"',
      '--added-casks="$ADDED_CASKS"', "options: --privileged"
    ], forbidden: ["HOMEBREW_DEVELOPER"])

    expect_workflow(publish_yml, required: [
      "workflow_dispatch:", "description: Expected pull request head commit SHA (optional)",
      "attestations: write", "id-token: write", "id: pull_bottles",
      'brew pr-pull --debug --retain-bottle-dir --tap="$GITHUB_REPOSITORY" --head-sha="$HEAD_SHA"',
      'brew pr-pull --debug --retain-bottle-dir --tap="$GITHUB_REPOSITORY" "$PULL_REQUEST"',
      "name: Generate build provenance",
      'subject-path: "${{ steps.pull_bottles.outputs.bottle_path }}/*.tar.gz"'
    ], forbidden: ["HOMEBREW_DEVELOPER", "pull_request_target", "workflow_run", "gh pr view"])

    expect_workflow(autobump_yml, required: [
      "- main", "runs-on: ubuntu-latest", 'brew bump --no-fork --open-pr --bump-synced --tap="$TAP_NAME"'
    ], forbidden: [
      "HOMEBREW_DEVELOPER", "pull_request_target", "workflow_run", "TAP_NEW_",
      'cron: "1 1 1 1 1"', "# this will be changed later and randomised by brew tap-new"
    ])
  end
end
