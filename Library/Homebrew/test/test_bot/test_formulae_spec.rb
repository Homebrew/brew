# typed: true
# frozen_string_literal: true

require "dev-cmd/test-bot"
require "test_bot"
require "utils/github/artifacts"

RSpec.describe Homebrew::TestBot::TestFormulae do
  subject(:test_formulae) do
    described_class.new(tap: nil, git: nil, dry_run: false, fail_fast: false, verbose: false)
  end

  describe "#cleanup_package_manager_caches" do
    it "removes caches that do not verify their contents but keeps content-addressed ones" do
      read_only = HOMEBREW_CACHE/"go_mod_cache/read-only"
      read_only.mkpath
      read_only.chmod(0555)
      (HOMEBREW_CACHE/"npm_cache").mkpath

      ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
      test_formulae.cleanup_package_manager_caches

      expect([HOMEBREW_CACHE/"go_mod_cache", HOMEBREW_CACHE/"npm_cache"]).to match([not_to_exist, exist])
    end
  end

  describe "#download_artifacts_from_previous_run!" do
    let!(:new_sha) do
      # Regression test: @downloaded_artifacts uses a hash with a default block, so we must use
      # [] (not .fetch) when accessing by SHA. Using .fetch(sha) would raise KeyError for new SHAs.
      "8e624f21ac73d02a609cfec1ce620ccfee3aa97c"
    end

    before do
      allow(GitHub).to receive(:pull_request_labels).with("owner", "repo", 1).and_return([])
      allow(GitHub::API).to receive_messages(credentials_type: :pat, open_graphql: { "repository" => {
        "object" => {
          "checkSuites" => {
            "nodes" => [
              {
                "status"      => "COMPLETED",
                "updatedAt"   => "2024-01-01T00:00:00Z",
                "workflowRun" => { "databaseId" => 1, "event" => "pull_request", "workflow" => { "name" => "CI" } },
                "checkRuns"   => { "nodes" => [{ "name" => "conclusion", "status" => "COMPLETED" }] },
              },
            ],
          },
        },
      } })
      allow(test_formulae).to receive_messages(
        previous_github_sha:  new_sha,
        github_event_payload: { "pull_request" => { "number" => 1 } },
        artifact_metadata:    [
          {
            "name"                 => "bottles",
            "archive_download_url" => "https://example.com/artifact",
            "id"                   => 1,
          },
        ],
      )
      allow(GitHub).to receive(:download_artifact)

      Dir.mktmpdir do |tmpdir|
        Dir.chdir(tmpdir) do
          with_env("GITHUB_REPOSITORY" => "owner/repo") do
            test_formulae.download_artifacts_from_previous_run!("bottles*", dry_run: false)
          end
        end
      end
    end

    it "does not raise KeyError when accessing downloaded_artifacts for a new SHA" do
      # Proves we passed the @downloaded_artifacts[sha] access for a new SHA without KeyError.
      expect(test_formulae.downloaded_artifacts[new_sha]).to include("bottles")
    end
  end

  context "when downloading artifacts for a pull request from the tap's own repository" do
    subject(:test_formulae) do
      described_class.new(tap:, git: "git", dry_run: false, fail_fast: false, verbose: false)
    end

    let(:tap) { Tap.fetch("thirdparty", "foo") }
    let(:workdir) { mktmpdir }
    let(:previous_sha) { "8e624f21ac73d02a609cfec1ce620ccfee3aa97c" }
    let(:older_sha) { "1f0a1e4d5c8b7a6f9e2d3c4b5a69788f7e6d5c4b" }

    def check_suite(run_id, event: "pull_request", workflow: "CI", check_run: "conclusion", status: "COMPLETED",
                    updated_at: "2024-01-01T00:00:00Z")
      {
        "status"      => status,
        "updatedAt"   => updated_at,
        "workflowRun" => { "databaseId" => run_id, "event" => event, "workflow" => { "name" => workflow } },
        "checkRuns"   => { "nodes" => [{ "name" => check_run, "status" => "COMPLETED" }] },
      }
    end

    def stub_check_suites(sha, check_suites)
      allow(GitHub::API).to receive(:open_graphql)
        .with(anything, variables: hash_including(commit: sha))
        .and_return({ "repository" => { "object" => { "checkSuites" => { "nodes" => check_suites } } } })
    end

    def stub_artifacts(run_id, names)
      artifacts = names.map { |name| { "name" => name, "id" => run_id, "archive_download_url" => "https://brew.sh/#{name}" } }
      allow(GitHub::API).to receive(:open_rest)
        .with(GitHub.url_to("repos", "thirdparty/homebrew-foo", "actions", "runs", run_id, "artifacts"))
        .and_return({ "total_count" => artifacts.count, "artifacts" => artifacts })
    end

    def download_bottles
      workdir.cd { test_formulae.download_artifacts_from_previous_run!("bottles*", dry_run: false) }
    end

    before do
      tap.path.mkpath
      event = { "before" => previous_sha, "pull_request" => { "number" => 1 } }
      event["pull_request"]["head"] = { "repo" => { "owner" => { "login" => "thirdparty" } } }
      ENV.update("GITHUB_ACTIONS" => "true", "GITHUB_REPOSITORY" => "thirdparty/homebrew-foo",
                 "GITHUB_REPOSITORY_OWNER" => "thirdparty",
                 "GITHUB_EVENT_PATH" => write_test_file(workdir/"github-event.json", JSON.generate(event)).to_s)
      allow(GitHub::API).to receive(:credentials_type).and_return(:pat)
      allow(GitHub).to receive(:pull_request_labels).with("thirdparty", "homebrew-foo", 1).and_return([])
      allow(GitHub).to receive(:download_artifact)
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

    it "downloads the matching artifacts of the latest completed CI run for the previous commit" do
      stub_check_suites(previous_sha, [
        check_suite(1), check_suite(2, updated_at: "2024-01-02T00:00:00Z"),
        check_suite(3, status: "IN_PROGRESS", updated_at: "2024-01-03T00:00:00Z"),
        check_suite(4, event: "push"), check_suite(5, workflow: "Triage tasks"), check_suite(6, check_run: "tests")
      ])
      stub_artifacts(2, ["bottles_macos-15", "logs"])

      expect(GitHub).to receive(:download_artifact).with("https://brew.sh/bottles_macos-15", "2")

      download_bottles
    end

    it "does not download anything when no run uploaded artifacts" do
      stub_check_suites(previous_sha, [check_suite(1), check_suite(2, check_run: "upload-metadata",
                                                                      event:     "pull_request_target",
                                                                      workflow:  "Triage tasks")])
      stub_artifacts(1, [])
      stub_artifacts(2, ["logs"])

      expect(GitHub).not_to receive(:download_artifact)

      download_bottles
    end

    it "follows the event payload artifact to the commit that last uploaded bottles" do
      stub_check_suites(previous_sha, [check_suite(1, event: "pull_request_target", workflow: "Triage tasks",
                                                      check_run: "upload-metadata")])
      stub_artifacts(1, ["event_payload"])
      stub_check_suites(older_sha, [check_suite(2)])
      stub_artifacts(2, ["bottles_macos-15"])
      allow(GitHub).to receive(:download_artifact).with("https://brew.sh/event_payload", "1") do
        Pathname("event.json").write(JSON.generate({ "before" => older_sha }))
      end

      download_bottles

      expect(test_formulae.downloaded_artifacts)
        .to eq({ previous_sha => ["event_payload"], older_sha => ["bottles_macos-15"] })
    end

    it "gives up on artifacts it already tried to download" do
      stub_check_suites(previous_sha, [check_suite(1)])
      stub_artifacts(1, ["bottles_macos-15"])
      download_bottles

      expect { download_bottles }
        .to output(/Already tried bottles_macos-15 from #{previous_sha}, giving up/).to_stderr
    end

    it "warns instead of failing when GitHub rejects the credentials" do
      allow(GitHub::API).to receive(:open_graphql)
        .and_raise(GitHub::API::AuthenticationFailedError.new(:env_token, "Bad credentials"))

      expect { download_bottles }.to output(/GitHub API Error: Bad credentials/).to_stderr
    end

    it "does not look for artifacts of a pull request from a fork" do
      ENV["GITHUB_REPOSITORY_OWNER"] = "upstream"

      expect(GitHub::API).not_to receive(:open_graphql)

      download_bottles
    end
  end

  context "when testing the dependents of formulae", :needs_macos do
    subject(:formulae_dependents) do
      Homebrew::TestBot::FormulaeDependents.new(tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false)
    end

    let(:workdir) { mktmpdir }
    let(:bottle_tag) { Utils::Bottles.tag.to_sym }

    def stub_plain_formulae(*names)
      names.each { |name| stub_formula_loader(formula(name, url: "https://brew.sh/#{name}-1.0.tar.gz")) }
    end

    # `run!` checks the exit status of `brew deps`.
    def stub_brew_deps(dependencies, succeed: true)
      dependencies.each do |name, names|
        allow(Utils).to receive(:popen_read).with("brew", "deps", any_args, name) do
          Utils.popen_read(succeed.to_s)
          names.join("\n")
        end
      end
    end

    def commands(*options)
      args = Homebrew::Cmd::TestBotCmd.new(options).args
      workdir.cd { formulae_dependents.run!(args:) }
      formulae_dependents.steps.map { |step| step.command.join(" ") }
    end

    # Makes `foo`, which has an `all` bottle and also depends on `baz`, a dependent of the tested formula `bar`.
    def stub_dependent(bottled_dependency:, requirements: [])
      tag = bottle_tag
      stub_formula_loader(formula("bar") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/bar-1.0.tar.gz"
        bottle { sha256 cellar: :any_skip_relocation, tag => TEST_SHA256 }
      end)
      stub_formula_loader(formula("baz") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/baz-1.0.tar.gz"
        bottle { sha256 cellar: :any_skip_relocation, tag => TEST_SHA256 } if bottled_dependency
      end)
      stub_formula_loader(formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"
        depends_on "bar"
        depends_on "baz"
        requirements.each { |requirement| depends_on requirement }
        bottle { sha256 cellar: :any_skip_relocation, all: TEST_SHA256 }
      end)
      allow(Utils).to receive(:safe_popen_read).with("brew", "uses", any_args).and_return("foo\n")
      formulae_dependents.testing_formulae = ["bar"]
    end

    def stub_free_disk_space(gigabytes)
      allow(Utils).to receive(:safe_popen_read).with(hash_including("BLOCKSIZE"), "df", HOMEBREW_CACHE.to_s)
                                               .and_return("Filesystem Size Used Free\ndisk 500 0 #{gigabytes}\n")
    end

    before do
      ENV.delete("GITHUB_ACTIONS")
      allow(GitHub::API).to receive(:credentials_type).and_return(:none)
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read).with("brew", any_args) { Utils.popen_read("true") }
      allow(Utils).to receive(:safe_popen_read).and_call_original
      allow(Utils).to receive(:safe_popen_read).with("brew", any_args).and_return("")
    end

    it "tests formulae that other tested formulae depend on first" do
      stub_plain_formulae("alpha", "beta", "gamma")
      stub_brew_deps({ "alpha" => %w[gamma other], "beta" => %w[gamma alpha], "gamma" => [] })
      formulae_dependents.testing_formulae = %w[alpha beta gamma]

      expect { commands("--dry-run") }.to output(
        /dependent_formulae!\(gamma\).*dependent_formulae!\(alpha\).*dependent_formulae!\(beta\)/m,
      ).to_stdout
    end

    it "fails when the dependencies of a formula cannot be determined" do
      stub_plain_formulae("alpha")
      stub_brew_deps({ "alpha" => [] }, succeed: false)
      formulae_dependents.testing_formulae = ["alpha"]

      expect { commands("--dry-run") }
        .to raise_error(RuntimeError, "Failed to determine dependencies for 'alpha'.")
    end

    context "with a tested formula" do
      before do
        stub_plain_formulae("alpha")
        formulae_dependents.tested_formulae = ["alpha"]
      end

      it "installs and unlinks a placeholder bottle on a dry run" do
        expect(commands("--dry-run")).to eq([
          "brew install --ignore-dependencies --skip-post-install $BOTTLE_FILENAME",
          "brew unlink alpha",
        ])
      end

      it "installs and unlinks the bottle built for the formula" do
        bottle = write_test_file(workdir.realpath/"alpha--1.0.#{bottle_tag}.bottle.tar.gz", "")

        expect(commands).to eq([
          "brew install --ignore-dependencies --skip-post-install #{bottle}",
          "brew unlink alpha",
        ])
      end

      it "fails when the bottle built for the formula is missing" do
        expect { commands }.to raise_error(RuntimeError, "Failed to find bottle for 'alpha'.")
      end
    end

    context "with a dependent of the formula under test" do
      it "installs the dependent when all its dependencies are bottled" do
        stub_dependent(bottled_dependency: true)

        expect(commands("--dry-run")).to include("brew install foo")
      end

      it "does not test the dependent when one of its dependencies is not bottled" do
        stub_dependent(bottled_dependency: false)

        expect(commands("--dry-run")).to be_empty
      end

      it "skips the dependent when its requirements are not satisfied", :needs_mac_tools do
        requirement = stub_const("MainframeRequirement", Class.new(Requirement) do
          fatal true
          satisfy { false }

          def message = "A mainframe is required."
        end)
        stub_dependent(bottled_dependency: true, requirements: [requirement])

        expect { commands("--dry-run") }.to output(/Warning: A mainframe is required\./).to_stderr
      end

      it "installs the version control tools a dependent needs to build from source" do
        requirements = %w[Mercurial Subversion].map do |name|
          { stub_const("#{name}Requirement", Class.new(Requirement)) => :build }
        end
        stub_dependent(bottled_dependency: true, requirements:)

        expect(commands("--dry-run", "--build-dependents-from-source"))
          .to include("brew install mercurial", "brew install subversion")
      end

      it "uninstalls formulae that the tested formulae do not depend on when disk space is low" do
        stub_dependent(bottled_dependency: true)
        stub_free_disk_space(5)
        allow(Utils).to receive(:safe_popen_read).with("brew", "list", any_args).and_return("bar\nbardep\nother\n")
        allow(Utils).to receive(:safe_popen_read).with("brew", "deps", "--full-name", "bar").and_return("bardep\n")

        expect(commands("--dry-run", "--cleanup")).to include("brew uninstall --force --ignore-dependencies other")
      end
    end

    context "with a dependent tested by the previous CI run for the pull request" do
      subject(:formulae_dependents) do
        Homebrew::TestBot::FormulaeDependents.new(tap: CoreTap.instance, git: "git", dry_run: true,
                                                  fail_fast: false, verbose: false)
      end

      let(:git) { ["git", "-C", CoreTap.instance.path.to_s] }
      let(:previous_sha) { Utils.safe_popen_read(*git, "rev-parse", "HEAD").chomp }
      let(:formula_path) { CoreTap.instance.new_formula_path("foo") }

      before do
        stub_dependent(bottled_dependency: true)
        stub_free_disk_space(400)
        write_test_file(formula_path, "# foo 1.0\n")
        Utils.safe_popen_read(*git, "init", "-b", "main")
        Utils.safe_popen_read(*git, "add", "-A")
        Utils.safe_popen_read(*git, "commit", "-m", "Add foo")
        head = { "repo" => { "owner" => { "login" => "Homebrew" } } }
        event = { "before" => previous_sha, "pull_request" => { "head" => head } }
        ENV.update("GITHUB_ACTIONS" => "true", "GITHUB_REPOSITORY_OWNER" => "Homebrew",
                   "GITHUB_EVENT_PATH" => write_test_file(workdir/"github-event.json", JSON.generate(event)).to_s)
        write_test_file(workdir/"artifact-cache/tested-dependents-#{Utils::Bottles.tag}.txt", "foo\n")
      end

      it "skips the dependent when nothing it needs has changed since" do
        expect { commands("--dry-run") }
          .to output(/^Warning: foo has been tested at #{previous_sha}$/).to_stderr
      end

      it "tests the dependent again when its formula has changed since" do
        write_test_file(formula_path, "# foo 2.0\n")

        expect(commands("--dry-run")).to include("brew install foo")
      end
    end
  end

  describe "#previous_run_artifact_specifier", :needs_macos do
    it "matches artifacts from `xcode-` prefixed GitHub runners" do
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("27"))

      expect(File.fnmatch?("dependents{,_#{test_formulae.previous_run_artifact_specifier}*}",
                           "dependents_xcode-27", File::FNM_EXTGLOB)).to be(true)
    end
  end
end
