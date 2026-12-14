# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/tap-new"
require "yaml"

RSpec.describe Homebrew::DevCmd::TapNew do
  sig { returns(String) }
  let(:tap_name) { "homebrew/foo" }

  it_behaves_like "parseable arguments"

  context "with the selected formulae in a GitHub Packages tap" do
    sig { returns(Tap) }
    let(:test_tap) { Tap.fetch("homebrew", "packages") }

    before { described_class.new(["--no-git", "--github-packages", test_tap.name]).run }

    after { FileUtils.rm_rf(test_tap.path) if test_tap }

    it "keeps the registry token" do
      workflow = YAML.load_file(test_tap.path/".github/workflows/tests.yml")
      steps = workflow.fetch("jobs").fetch("test-bot").fetch("steps")
      expect(steps.filter_map { |step| step["run"] if step.dig("env", "HOMEBREW_DOCKER_REGISTRY_TOKEN") })
        .to contain_exactly(a_string_including("--only-formulae --root-url=",
                                               '--testing-formulae="$TESTING_FORMULAE"'))
    end

    it "attests the bottles and then uploads each with its attestation" do
      steps = YAML.load_file(test_tap.path/".github/workflows/publish.yml").dig("jobs", "pr-pull", "steps")
      expect(steps.map { |step| [step["id"], step.dig("env", "ATTESTATION_BUNDLE"), step["run"]] }.last(3)).to eq([
        ["attest", nil, nil],
        [nil, "${{ steps.attest.outputs.bundle-path }}",
         'brew pr-upload --debug --attestation-bundle="$ATTESTATION_BUNDLE"'],
        [nil, nil, nil],
      ])
    end
  end

  sig { params(path: Pathname, required: T::Array[String], forbidden: T::Array[String]).void }
  def expect_workflow(path, required:, forbidden:)
    workflow = path.read
    YAML.parse(workflow)
    expect(workflow).to include(*required)
    expect(workflow).not_to include(*forbidden)
  end

  sig { returns(Tap) }
  def generated_tap = Tap.fetch("homebrew", "generated")

  # Whether each kind of tap says that every bottle has an attestation, and what its publish workflow holds.
  test_each_hash({
    "a GitHub Packages tap"         => [
      [], true, ["packages: write", "uses: actions/attest@"], ["TAP_NEW_", "tap-new-"]
    ],
    "a GitHub Releases tap"         => [
      ["--github-releases"], false, ["uses: actions/attest@"],
      ["packages: write", "ATTESTATION_BUNDLE", "--attestation-bundle", "TAP_NEW_"]
    ],
    # `brew` cannot verify the attestations that GitHub signs for a private repository.
    "a private GitHub Packages tap" => [
      ["--private"], false, ["packages: write", "run: brew pr-upload --debug\n"],
      ["attest", "id-token", "ATTESTATION_BUNDLE", "TAP_NEW_", "tap-new-"]
    ],
    "a private GitHub Releases tap" => [
      ["--private", "--github-releases"], false, ["run: brew pr-upload --debug\n"],
      ["attest", "id-token", "packages: write", "TAP_NEW_", "tap-new-"]
    ],
  }) do |kind, (options, attests, required, forbidden)|
    describe "generating #{kind}" do
      before { described_class.new(["--no-git", *options, generated_tap.name]).run }

      after { FileUtils.rm_rf(generated_tap.path) }

      it "says whether every bottle has an attestation" do
        expect((generated_tap.path/Tap::HOMEBREW_TAP_ATTESTATIONS_FILE).exist?).to be(attests)
      end

      it "generates a publish workflow that fits it" do
        expect_workflow(generated_tap.path/".github/workflows/publish.yml", required:, forbidden:)
      end

      it "names a root URL in the test workflow only for GitHub Packages" do
        expect((generated_tap.path/".github/workflows/tests.yml").read.include?("--root-url="))
          .to be(options.exclude?("--github-releases"))
      end
    end
  end

  context "with a newly initialised tap" do
    sig { returns(Pathname) }
    subject(:dir) { Tap.fetch(tap_name).path }

    sig { returns(T::Hash[Pathname, T::Hash[Symbol, T::Array[String]]]) }
    let(:workflows) do
      YAML.parse((dir/".github/dependabot.yml").read)
      {
        dir/".github/workflows/tests.yml"    => { required: [
          "brew test-bot --only-packages-detect", "brew test-bot --only-casks",
          '--testing-formulae="$TESTING_FORMULAE"', '--testing-casks="$TESTING_CASKS"',
          '--added-casks="$ADDED_CASKS"', "options: --privileged"
        ], forbidden: ["HOMEBREW_DEVELOPER"] },
        dir/".github/workflows/publish.yml"  => { required: [
          "workflow_dispatch:", "description: Expected pull request head commit SHA (optional)",
          "attestations: write", "id-token: write", "id: pull_bottles",
          'brew pr-pull --debug --no-upload --retain-bottle-dir --tap="$GITHUB_REPOSITORY" --head-sha="$HEAD_SHA"',
          'brew pr-pull --debug --no-upload --retain-bottle-dir --tap="$GITHUB_REPOSITORY" "$PULL_REQUEST"',
          "name: Generate build provenance", "if: steps.pull_bottles.outputs.bottle_path",
          'subject-path: "${{ steps.pull_bottles.outputs.bottle_path }}/*.tar.gz"'
        ], forbidden: ["HOMEBREW_DEVELOPER", "pull_request_target", "workflow_run", "gh pr view"] },
        dir/".github/workflows/autobump.yml" => { required: [
          "- main", "runs-on: ubuntu-latest", 'brew bump --no-fork --open-pr --bump-synced --tap="$TAP_NAME"'
        ], forbidden: [
          "HOMEBREW_DEVELOPER", "pull_request_target", "workflow_run", "TAP_NEW_",
          'cron: "1 1 1 1 1"', "# this will be changed later and randomised by brew tap-new"
        ] },
      }
    end

    before { ENV.update("HOMEBREW_GIT_NAME" => "Homebrew Test", "HOMEBREW_GIT_EMAIL" => "test@example.com") }

    it "initializes a new tap with a README file and GitHub Actions CI", :aggregate_failures, :integration_test do
      expect { brew "tap-new", "--verbose", tap_name }
        .to output(%r{homebrew/foo}).to_stdout.and be_a_success.and not_to_output.to_stderr
      expect((dir/"README.md").read).to include("## How do I install packages?", "brew install #{tap_name}/<package>")
      expect(Utils.safe_popen_read("git", "-C", dir, "log", "-1", "--format=%s")).to eq("Create #{tap_name} tap\n")
      workflows.each { |path, checks| expect_workflow(path, **checks) }
    end
  end
end
