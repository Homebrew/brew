# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/release"

RSpec.describe Homebrew::DevCmd::Release do
  it_behaves_like "parseable arguments"

  describe "#run" do
    before do
      allow(SystemCommand).to receive(:safe_system)
    end

    test_each(["--major", "--minor", nil].product([true, false])) do |version_flag, has_sponsors|
      context "with a local checkout" do
        let(:readme) { mktmpdir/"README.md" }

        let(:expected) do
          <<~'MARKDOWN'
            - [A change](https://example.com/pr)

            Thanks to our top sponsors, Top One and Top \[Two\] \\, for supporting Homebrew.
          MARKDOWN
        end

        before do
          stub_const("HOMEBREW_REPOSITORY", readme.dirname)

          readme.write <<~'MARKDOWN'
            [![Infrastructure](https://example.com/infrastructure.png)](https://example.com)
            Homebrew is generously supported by Named Sponsor and many others.
            <!-- release-sponsors -->
            [![Top One](https://example.com/one.png)](https://example.com/one)
            [![Top \[Two\] \\](https://example.com/two.png)](https://example.com/two)
            <!-- /release-sponsors -->
          MARKDOWN
          readme.write readme.read.gsub(/^\[!\[Top.*\n/, "") unless has_sponsors
          allow(Utils).to receive(:safe_popen_read)
            .with("git", "-C", HOMEBREW_REPOSITORY, "show", "origin/main:README.md")
            .and_return(readme.read)
          readme.write <<~MARKDOWN
            <!-- release-sponsors -->
            [![Local Sponsor](https://example.com/local.png)](https://example.com/local)
            <!-- /release-sponsors -->
          MARKDOWN
          allow(Homebrew::EnvConfig).to receive(:no_auto_update?).and_return(false)
          allow(GitHub).to receive_messages(
            issues:                 [],
            get_latest_release:     { "tag_name" => "1.2.3" },
            get_release:            { "published_at" => "2020-01-01" },
            generate_release_notes: { "body" => "* A change by @contributor in https://example.com/pr" },
          )
        end

        it "reads release sponsors #{has_sponsors} from origin/main for #{version_flag.inspect} blog notes" do
          message = not_to_output(/Thanks to our top sponsors/).to_stdout
          message = output(/#{Regexp.escape(expected)}/).to_stdout if version_flag && has_sponsors
          expect { described_class.new([version_flag].compact).run }.to message
        end
      end
    end

    test_each([
      ["--major", false, [:fetch, :notes, :sponsors, :notes]],
      ["--minor", false, [:fetch, :notes, :sponsors, :notes]],
      [nil, false, [:notes]],
      [nil, true, [:fetch, :notes]],
    ]) do |version_flag, no_auto_update, expected_events|
      context "when preparing release notes" do
        let(:events) { [] }

        let(:command) { described_class.new([version_flag].compact) }

        before do
          allow(command).to receive_messages(puts: nil, opoo: nil, ohai: nil)
          allow(Homebrew::EnvConfig).to receive(:no_auto_update?).and_return(no_auto_update)
          allow(SystemCommand).to receive(:safe_system).with(
            "git", "-C", HOMEBREW_REPOSITORY, "fetch", "origin"
          ) { events << :fetch }
          allow(GitHub).to receive_messages(
            issues:             [],
            get_latest_release: { "tag_name" => "1.2.3" },
            get_release:        { "published_at" => "2020-01-01" },
          )

          allow(GitHub).to receive(:generate_release_notes) do
            events << :notes
            { "body" => "Release notes" }
          end
          allow(Utils)
            .to receive(:safe_popen_read).with("git", "-C", HOMEBREW_REPOSITORY, "show", "origin/main:README.md") do
            events << :sponsors
            ""
          end

          command.run
        end

        it "refreshes origin before notes for #{version_flag.inspect} with no auto-update #{no_auto_update}" do
          expect(events).to eq(expected_events)
        end
      end
    end

    describe "release workflow" do
      let!(:command) { described_class.new(["--force"]) }
      let(:release_url) { "https://github.com/Homebrew/brew/releases/tag/1.2.4" }

      def releases_request
        receive(:open_rest).with(
          "#{GitHub::API_URL}/repos/Homebrew/brew/releases?per_page=#{GitHub::MAX_PER_PAGE}",
          request_method: :GET,
          scopes:         GitHub::CREATE_ISSUE_FORK_OR_PR_SCOPES,
        )
      end

      before do
        allow(Homebrew::EnvConfig).to receive(:no_auto_update?).and_return(false)
        allow(GitHub).to receive_messages(
          issues:                  [],
          get_latest_release:      { "tag_name" => "1.2.3" },
          generate_release_notes:  { "body" => "Release notes" },
          workflow_dispatch_event: nil,
        )
        allow(Utils).to receive(:safe_popen_read).with(
          "git", "-C", HOMEBREW_REPOSITORY, "rev-parse", "origin/main"
        ).and_return("local-sha\n")
        allow(GitHub::API).to receive(:commit).with("Homebrew", "brew").and_return({ "sha" => "local-sha" })
        allow(GitHub::API).to releases_request.and_return([])
        allow(GitHub::API).to receive(:open_rest)
          .with("#{GitHub::API_URL}/repos/Homebrew/brew/actions/workflows/release.yml/runs?event=workflow_dispatch&per_page=5")
          .and_return({ "workflow_runs" => [{ "head_sha" => "local-sha", "created_at" => (Time.now + 60).iso8601,
                                              "status" => "completed", "conclusion" => "success" }] })
        allow(command).to receive(:sleep)
        allow(Utils::Browser).to receive(:open)
      end

      it "requires an up-to-date origin/main before triggering the workflow", :aggregate_failures do
        expect(GitHub::API).to receive(:commit).with("Homebrew", "brew").and_return({ "sha" => "upstream-sha" })
        expect(GitHub).not_to receive(:workflow_dispatch_event)

        expect { command.run }
          .to raise_error(SystemExit)
          .and output(/Run `brew update` before `brew release --force`\./).to_stderr
      end

      it "fails when existing releases cannot be checked" do
        allow(GitHub::API).to releases_request.and_raise(GitHub::API::Error, "unavailable")

        expect { command.run }
          .to raise_error(SystemExit).and output(/Unable to check existing releases: unavailable!/).to_stderr
      end

      it "refuses to release a version that already has draft and published releases", :aggregate_failures do
        draft_url = "https://github.com/Homebrew/brew/releases/untagged-1"
        allow(GitHub::API).to releases_request.and_return([
          { "name" => "1.2.4", "draft" => true, "html_url" => draft_url },
          { "name" => "1.2.4", "draft" => false, "html_url" => release_url },
        ])
        expect(GitHub).not_to receive(:workflow_dispatch_event)

        expect { command.run }.to raise_error(SystemExit).and output(<<~EOS).to_stderr
          Error: Draft releases already exist for 1.2.4. Delete them in the web interface first:
            #{draft_url}
          Published releases already exist for 1.2.4. Run `brew update` instead:
            #{release_url}
        EOS
      end

      it "fails when the workflow cannot be triggered" do
        allow(GitHub).to receive(:workflow_dispatch_event).and_raise(GitHub::API::Error, "forbidden")

        expect { command.run }
          .to raise_error(SystemExit).and output(/Unable to trigger workflow: forbidden!/).to_stderr
      end

      it "triggers the workflow for the next patch version and opens the created release", :aggregate_failures do
        allow(GitHub::API).to releases_request.and_return([], [{ "name" => "1.2.4", "html_url" => release_url }])
        expect(GitHub).to receive(:workflow_dispatch_event)
          .with("Homebrew", "brew", "release.yml", "main", tag: "1.2.4")
        expect(Utils::Browser).to receive(:open).with(release_url)

        expect { command.run }.to output(/Release created at:\n  #{Regexp.escape(release_url)}\n/).to_stdout
      end

      it "opens the releases page when the created release cannot be located", :aggregate_failures do
        allow(GitHub::API).to releases_request
          .and_invoke(->(*, **) { [] }, ->(*, **) { raise GitHub::API::Error, "unavailable" })
        expect(Utils::Browser).to receive(:open).with("https://github.com/Homebrew/brew/releases")

        expect { command.run }.to output(/Unable to locate created release: unavailable/).to_stderr
      end
    end

    context "when checking previous releases" do
      before do
        allow(Homebrew::EnvConfig).to receive(:no_auto_update?).and_return(false)
        allow(GitHub).to receive_messages(
          issues:                 [],
          get_latest_release:     { "tag_name" => "1.2.3" },
          get_release:            { "published_at" => Date.today.iso8601 },
          generate_release_notes: { "body" => "Release notes" },
        )
        allow(Utils).to receive(:safe_popen_read).and_return("")
      end

      it "fails when Homebrew/brew has no releases" do
        allow(GitHub).to receive(:get_latest_release)
          .with("Homebrew", "brew")
          .and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

        expect { described_class.new([]).run }
          .to raise_error(SystemExit).and output(/No existing releases found!/).to_stderr
      end

      it "refuses a minor release less than a month after the latest major/minor release" do
        expect { described_class.new(["--minor"]).run }
          .to raise_error(SystemExit)
          .and output(%r{The latest major/minor release was less than one month ago\.}).to_stderr
      end

      it "warns when the latest major/minor release cannot be found" do
        allow(GitHub).to receive(:get_release)
          .with("Homebrew", "brew", "1.2.0")
          .and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

        expect { described_class.new(["--major"]).run }
          .to output(%r{Unable to determine the release date of the latest major/minor release\.}).to_stderr
      end
    end

    it "refuses to release when open release blockers exist" do
      allow(Homebrew::EnvConfig).to receive(:no_auto_update?).and_return(false)
      allow(GitHub).to receive(:issues)
        .with(repo: "Homebrew/brew", state: "open", labels: "release blocker")
        .and_return([{ "html_url" => "https://github.com/Homebrew/brew/issues/12345" }])

      expect { described_class.new([]).run }.to raise_error(SystemExit).and output(%r{issues/12345}).to_stderr
    end

    context "when open major/minor release blockers exist for a major release" do
      let!(:command) { described_class.new(["--major"]) }

      before do
        allow(Homebrew::EnvConfig).to receive(:no_auto_update?).and_return(false)
        allow(GitHub).to receive(:issues).with(repo: "Homebrew/brew", state: "open", labels: "release blocker")
                                         .and_return([])
        allow(GitHub).to receive(:issues)
          .with(repo: "Homebrew/brew", state: "open", labels: "major/minor release blocker")
          .and_return([{ "html_url" => "https://github.com/Homebrew/brew/pull/54321" }])
      end

      it "refuses to release" do
        expect { command.run }.to raise_error(SystemExit).and output(%r{pull/54321}).to_stderr
      end
    end
  end

  describe "#wait_for_release_workflow" do
    let(:command) { described_class.new([]) }
    let(:dispatch_time) { Time.utc(2026, 11, 15) }
    let(:workflow_run) do
      { "head_sha" => "release-sha", "created_at" => dispatch_time.iso8601,
        "status" => "completed", "conclusion" => "success", "html_url" => "https://example.com/run" }
    end

    before do
      allow(command).to receive(:sleep)
      allow(GitHub::API).to receive(:open_rest)
        .with("#{GitHub::API_URL}/repos/Homebrew/brew/actions/workflows/release.yml/runs?event=workflow_dispatch&per_page=5")
        .and_return({ "workflow_runs" => [workflow_run] })
    end

    it "ignores runs for other commits or before dispatch" do
      allow(GitHub::API).to receive(:open_rest).and_return({
        "workflow_runs" => [workflow_run.merge("head_sha" => "other-sha", "conclusion" => "failure"),
                            workflow_run.merge("created_at" => (dispatch_time - 1).iso8601,
                                               "conclusion" => "failure"),
                            workflow_run],
      })

      expect(command.wait_for_release_workflow("release.yml", "release-sha", dispatch_time)).to eq("success")
    end

    it "finds a run created in the same second as dispatch" do
      expect(command.wait_for_release_workflow("release.yml", "release-sha", dispatch_time + 0.5)).to eq("success")
    end

    it "waits longer for the first poll and stops after completion" do
      sleeps = []
      allow(command).to receive(:sleep) { |seconds| sleeps << seconds }
      allow(GitHub::API).to receive(:open_rest).and_return(
        { "workflow_runs" => [workflow_run.merge("status" => "in_progress")] },
        { "workflow_runs" => [workflow_run] },
      )

      command.wait_for_release_workflow("release.yml", "release-sha", dispatch_time)

      expect(sleeps).to eq([15, 5])
    end

    it "returns no conclusion when the workflow never completes" do
      polls = 0
      allow(GitHub::API).to receive(:open_rest) do
        polls += 1
        { "workflow_runs" => [workflow_run.merge("status" => "in_progress")] }
      end

      conclusion = command.wait_for_release_workflow("release.yml", "release-sha", dispatch_time)

      expect([conclusion, polls]).to eq([nil, 180])
    end

    it "fails when no matching workflow run exists" do
      allow(GitHub::API).to receive(:open_rest).and_return({ "workflow_runs" => [] })

      expect { command.wait_for_release_workflow("release.yml", "release-sha", dispatch_time) }
        .to raise_error(SystemExit).and output(/Unable to find workflow for commit: release-sha!/).to_stderr
    end

    it "fails when the workflow status cannot be checked" do
      allow(GitHub::API).to receive(:open_rest).and_raise(GitHub::API::Error, "unavailable")

      expect { command.wait_for_release_workflow("release.yml", "release-sha", dispatch_time) }
        .to raise_error(SystemExit).and output(/Unable to check workflow status: unavailable!/).to_stderr
    end
  end

  describe "release lookup helpers" do
    let(:command) { described_class.new([]) }
    let(:releases) do
      [
        {
          "id"         => 1,
          "name"       => "1.2.3",
          "created_at" => "2025-01-01T00:00:00Z",
          "html_url"   => "https://github.com/Homebrew/brew/releases/tag/1.2.3",
        },
        {
          "id"         => 2,
          "name"       => "1.2.3",
          "created_at" => "2025-01-02T00:00:00Z",
          "html_url"   => "https://github.com/Homebrew/brew/releases/tag/1.2.3-2",
        },
        {
          "id"         => 3,
          "name"       => "1.2.2",
          "created_at" => "2024-12-31T00:00:00Z",
          "html_url"   => "https://github.com/Homebrew/brew/releases/tag/1.2.2",
        },
        {
          "id"         => 4,
          "name"       => nil,
          "tag_name"   => "1.2.3",
          "created_at" => "2025-01-03T00:00:00Z",
          "html_url"   => "https://github.com/Homebrew/brew/releases/tag/1.2.3-3",
        },
      ]
    end

    before do
      allow(GitHub::API).to receive(:open_rest).and_return(releases)
    end

    it "filters releases by name or tag name" do
      matching = command.matching_releases("1.2.3")
      expect(matching.map { |release| release["id"] }).to eq([1, 2, 4])
    end

    it "selects the latest matching release by creation time" do
      latest = command.latest_matching_release("1.2.3")
      expect(latest["id"]).to eq(4)
    end

    it "treats a matching release without a valid creation time as the oldest" do
      releases << { "id" => 5, "name" => "1.2.3", "created_at" => "not a time" }

      expect(command.latest_matching_release("1.2.3")["id"]).to eq(4)
    end
  end

  it "stops before dispatch if the local main reference is stale" do
    allow(Utils).to receive(:safe_popen_read).and_return("old")
    allow(GitHub::API).to receive(:commit).and_return({ "sha" => "new" })
    expect { described_class.new([]).release_commit }.to raise_error(SystemExit)
  end

  it "stops before dispatch if upstream main cannot be checked" do
    allow(Utils).to receive(:safe_popen_read).and_return("old")
    allow(GitHub::API).to receive(:commit).and_raise(GitHub::API::Error, "unavailable")

    expect { described_class.new([]).release_commit }
      .to raise_error(SystemExit).and output(%r{Unable to check upstream Homebrew/brew main: unavailable!}).to_stderr
  end

  it "stops if release blockers cannot be checked" do
    allow(GitHub).to receive(:issues).and_raise(GitHub::API::Error, "unavailable")

    expect { described_class.new([]).check_release_blockers }
      .to raise_error(SystemExit).and output(/Unable to check for release blockers: unavailable!/).to_stderr
  end

  it "checks both blocker labels for a minor release" do
    allow(GitHub).to receive(:issues).and_return([])
    expect(GitHub).to receive(:issues).with(repo: "Homebrew/brew", state: "open",
                                            labels: "major/minor release blocker").and_return([])
    described_class.new(["--minor"]).check_release_blockers
  end
end
