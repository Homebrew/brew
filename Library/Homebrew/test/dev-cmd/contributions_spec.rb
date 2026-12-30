# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "cleanup"
require "dev-cmd/contributions"
require "utils/github"

RSpec.describe Homebrew::DevCmd::Contributions do
  sig { returns(T::Hash[String, [Pathname, String]]) }
  def primary_repository_refs
    Homebrew::DevCmd::Contributions::PRIMARY_REPOS.to_h do |repository|
      [repository, [Pathname("/#{repository}"), "origin/HEAD"]]
    end
  end

  sig { params(command: Homebrew::DevCmd::Contributions).returns(T::Hash[String, [Pathname, String]]) }
  def stub_contribution_repositories(command)
    repository_refs = primary_repository_refs
    allow(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["contributions"])
    allow(command).to receive(:prepare_contribution_repositories)
      .with(Homebrew::DevCmd::Contributions::PRIMARY_REPOS, required: true)
      .and_return(repository_refs)
    repository_refs
  end

  sig {
    params(command: Homebrew::DevCmd::Contributions, repositories: T::Hash[String, [Pathname, String]])
      .returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]])
  }
  def scan_primary_repositories(command, repositories)
    command.scan_contributions(
      "Homebrew", repositories.keys, repositories, { "alice" => "Alice" },
      from: "2025-12-01", to: "2026-03-01", skip_reviews_if_lead_met: true, progress: true
    )
  end

  sig {
    params(command: Homebrew::DevCmd::Contributions, repository: String, username: String, name: T.nilable(String),
           local: T::Boolean, skip_reviews: T::Boolean)
      .returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]])
  }
  def scan_repository(command, repository, username: "alice", name: nil, local: true, skip_reviews: false)
    refs = local ? { repository => [Pathname("/#{repository}"), "origin/HEAD"] } : {}
    command.scan_contributions(
      "Homebrew", [repository], refs, { username => name || username },
      from: "2026-01-01", to: "2026-02-01", skip_reviews_if_lead_met: skip_reviews, progress: false
    )
  end

  sig { returns(T::Hash[Symbol, Integer]) }
  def empty_contributions
    { merged_pr_author: 0, merged_pr_merger: 0, merged_pr: 0, approved_pr_review: 0, coauthor: 0 }
  end

  sig { params(contents: String, date: String).void }
  def stub_quarter_end_readme(contents, date: "2025-08-31")
    repository_path = Pathname("/Homebrew/brew")
    allow(Utils).to receive(:safe_popen_read)
      .with(Utils::Git.git, "-C", repository_path, "rev-list", "-1", "--before=#{date}T23:59:59Z",
            "origin/HEAD", "--", "README.md")
      .and_return("quarter-end-ref\n")
    allow(Utils).to receive(:safe_popen_read)
      .with(Utils::Git.git, "-C", repository_path, "show", "quarter-end-ref:README.md")
      .and_return(contents)
  end

  before do
    stub_const("HOMEBREW_CACHE", mktmpdir)
    allow(GitHub::API).to receive(:open_rest).and_return({})
  end

  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "contributions"

  context "without conflating names or email local parts" do
    sig { returns(T::Array[T::Array[String]]) }
    let(:results) do
      command = described_class.new([])
      [
        ["Alice Example", "a.example@example.com"],
        ["Alex", "unknown@example.com"],
        ["Alex", "bob@example.com"],
        ["A. Example", "123+alice@users.noreply.github.com"],
        ["Unknown", "alice@unrelated.example.com"],
      ].map do |name, email|
        output = ["merge", "base tip", name, email, name, email, "Merge pull request #123 from contributor/topic"]
                 .join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)
        command.parse_git_log(
          output, { "alice" => "alice", "bob" => "bob" },
          github_identities: { "alice" => ["Alice Example", "Alex", "a.example@example.com"],
                               "bob"   => ["Alex", "bob@example.com"] }
        ).select { |_, contributions| contributions.fetch(:merged_pr_merger).positive? }.keys
      end
    end

    it "matches merger identities" do
      expect(results).to eq([["alice"], [], ["bob"], ["alice"], []])
    end
  end

  it "does not learn maintainer merger identities from someone else's PR commits" do
    command = described_class.new(["--maintainer-report-csv=2026-1"])
    output = [
      ["merge", "base tip", "Alice", "alice@example.com", "GitHub", "noreply@github.com",
       "Merge pull request #123 from bob/topic"],
      ["tip", "base", "Alice", "alice@example.com", "Alice", "alice@example.com", "Help Bob"],
    ].map { |fields| fields.join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR) }
     .join(Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR)

    expect(command.parse_git_log(output, { "alice" => "Alice", "bob" => "Bob" })
      .transform_values { |counts| counts.fetch(:merged_pr_merger) }).to eq("alice" => 1, "bob" => 0)
  end

  it "documents the governance reporting quarters" do
    help_text = described_class.parser.generate_help_text.gsub(/\s+/, " ")
    expected = [
      "--maintainer-report-csv=2026-2",
      "current directory",
      "brew-contributions-FROM-to-TO-USER.csv",
      "--from and --to",
      "Only Maintainers listed at the end of that period are included",
      "role recommendations use up to four full quarters of reports",
      "Completed-period GitHub searches are cached in Homebrew's cache",
      "Merge and approval checks stop once the activity thresholds are met",
      "YEAR-1 is December of the previous year through February",
      "YEAR-2 is March through May",
      "YEAR-3 is June through August",
      "YEAR-4 is September through November",
    ]
    expect(help_text).to include(*expected)
  end

  context "with reviews before the merge" do
    before do
      allow(GitHub::API).to receive(:paginate_graphql)
        .with(include("mergedAt", "author { login }"), variables: include(number: 123)) do |_query, **, &block|
        block.call("repository" => { "pullRequest" => {
          "mergedAt" => "2026-01-20T00:00:00Z", "author" => { "login" => "author" },
          "timelineItems" => {
            "nodes"    => [
              { "id" => "review-1", "author" => { "login" => "author" }, "submittedAt" => "2025-12-01T00:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
              { "id" => "review-2", "author" => { "login" => "carol" }, "submittedAt" => "2025-12-10T00:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => false },
              { "id" => "review-3", "author" => { "login" => "alice" }, "submittedAt" => "2025-12-31T23:59:59Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
              { "id" => "review-4", "author" => { "login" => "bob" }, "submittedAt" => "2026-01-15T12:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
              { "id" => "review-5", "author" => { "login" => "alice" }, "submittedAt" => "2026-01-16T12:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
            ],
            "pageInfo" => { "hasNextPage" => false },
          }
        } })
      end
    end

    it "counts only the first approver in brew and each approver in core and cask" do
      command = described_class.new([])
      results = [
        ["Homebrew/brew", "alice"], ["Homebrew/brew", "bob"],
        ["Homebrew/homebrew-core", "bob"], ["Homebrew/homebrew-cask", "bob"],
        ["Homebrew/brew", "carol"], ["Homebrew/brew", "author"]
      ].map do |repository, user|
        command.approved_pull_request?(repository, 123, user, from: "2026-01-01", to: "2026-02-01")
      end
      expect(results).to eq([true, false, true, true, false, false])
    end
  end

  context "with multiple users and reporting periods" do
    sig { returns([T::Array[T::Boolean], Integer]) }
    let(:approval_results) do
      command = described_class.new([])
      calls = 0
      allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
        calls += 1
        block.call("repository" => { "pullRequest" => {
          "mergedAt" => "2026-01-20T00:00:00Z", "author" => { "login" => "author" },
          "timelineItems" => {
            "nodes"    => [{ "id" => "review", "author" => { "login" => "alice" },
                          "submittedAt" => "2026-01-15T12:00:00Z",
                          "state" => "APPROVED", "authorCanPushToRepository" => true }],
            "pageInfo" => { "hasNextPage" => false },
          }
        } })
      end
      results = [
        ["alice", "2025-12-01", "2026-01-01"], ["alice", "2026-01-01", "2026-02-01"],
        ["alice", "2025-12-01", "2026-03-01"], ["bob", "2026-01-01", "2026-02-01"],
        ["alice", "2026-02-01", "2026-03-01"]
      ].map { |user, from, to| command.approved_pull_request?("Homebrew/brew", 123, user, from:, to:) }
      [results, calls]
    end

    it "reuses the approval query without moving the merge date" do
      expect(approval_results).to eq([[false, true, true, false, false], 1])
    end
  end

  context "with a reporting period" do
    sig { returns(T::Array[T::Boolean]) }
    let(:results) do
      [nil, "2025-12-31T23:59:59Z", "2026-02-01T00:00:00Z"].each_with_index.map do |merged_at, index|
        command = described_class.new([])
        allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
          block.call("repository" => { "pullRequest" => {
            "mergedAt" => merged_at, "author" => { "login" => "author" },
            "timelineItems" => {
              "nodes"    => [{ "id" => "review-6", "author" => { "login" => "alice" },
                              "submittedAt" => "2026-01-15T12:00:00Z",
                            "state" => "APPROVED", "authorCanPushToRepository" => true }],
              "pageInfo" => { "hasNextPage" => false },
            }
          } })
        end

        command.approved_pull_request?("Homebrew/brew", 123 + index, "alice", from: "2026-01-01", to: "2026-02-01")
      end
    end

    it "excludes unmerged PRs and merges outside the period" do
      expect(results).to eq([false, false, false])
    end
  end

  context "with superseded approvals and post-merge reviews" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new([]) }

    it "ignores both kinds of review" do
      allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
        block.call("repository" => { "pullRequest" => {
          "mergedAt" => "2026-01-20T00:00:00Z", "author" => { "login" => "author" },
          "timelineItems" => {
            "nodes"    => [
              { "id" => "review-7", "author" => { "login" => "alice" }, "submittedAt" => "2026-01-01T00:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
              { "id" => "review-8", "author" => { "login" => "alice" }, "submittedAt" => "2026-01-02T00:00:00Z",
                "state" => "CHANGES_REQUESTED", "authorCanPushToRepository" => true },
              { "id" => "review-9", "author" => { "login" => "bob" }, "submittedAt" => "2026-01-03T00:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
              { "id" => "review-10", "author" => { "login" => "alice" }, "submittedAt" => "2026-01-21T00:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true },
            ],
            "pageInfo" => { "hasNextPage" => false },
          }
        } })
      end

      expect(command.approved_pull_request?("Homebrew/brew", 123, "alice",
                                            from: "2026-01-01", to: "2026-02-01")).to be false
    end
  end

  context "with multiple review pages" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new([]) }

    before do
      allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
        [[], [{ "id" => "review-11", "author" => { "login" => "alice" }, "submittedAt" => "2026-01-15T12:00:00Z",
                "state" => "APPROVED", "authorCanPushToRepository" => true }]].each do |nodes|
          block.call("repository" => { "pullRequest" => {
            "mergedAt" => "2026-01-20T00:00:00Z", "author" => { "login" => "author" },
            "timelineItems" => { "nodes" => nodes, "pageInfo" => { "hasNextPage" => nodes.empty? } }
          } })
        end
      end
    end

    it "finds the first qualifying approval" do
      expect(command.approved_pull_request?("Homebrew/brew", 123, "alice",
                                            from: "2026-01-01", to: "2026-02-01")).to be true
    end
  end

  context "with approvals dismissed after pushes" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new([]) }

    before do
      allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
        block.call("repository" => { "pullRequest" => {
          "mergedAt" => "2026-01-20T00:00:00Z", "author" => { "login" => "author" },
          "timelineItems" => {
            "nodes"    => [
              { "id" => "alice-review", "author" => { "login" => "alice" },
                "submittedAt" => "2026-01-01T00:00:00Z", "state" => "DISMISSED",
                "authorCanPushToRepository" => true },
              { "createdAt" => "2026-01-02T00:00:00Z", "previousReviewState" => "APPROVED",
                "review" => { "id" => "alice-review", "author" => { "login" => "alice" },
                              "submittedAt" => "2026-01-01T00:00:00Z", "state" => "DISMISSED",
                              "authorCanPushToRepository" => true } },
              { "id" => "bob-review", "author" => { "login" => "bob" },
                "submittedAt" => "2026-01-03T00:00:00Z", "state" => "APPROVED",
                "authorCanPushToRepository" => true },
            ],
            "pageInfo" => { "hasNextPage" => false },
          }
        } })
      end
    end

    it "retains the approvals in core and cask but not brew" do
      expect(Homebrew::DevCmd::Contributions::PRIMARY_REPOS.map do |repository|
        command.approved_pull_request?(repository, 123, "alice", from: "2026-01-01", to: "2026-02-01")
      end).to eq([false, true, true])
    end
  end

  it "counts manual issue closures without duplicating PRs, self-closures or repeated closures" do
    command = described_class.new([])
    allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
      block.call("repository" => { "issues" => {
        "nodes" => [
          { "createdAt" => "2025-12-01T00:00:00Z", "author" => { "login" => "bob" }, "timelineItems" => {
            "nodes" => [
              { "actor" => { "login" => "alice" }, "createdAt" => "2026-01-10T00:00:00Z" },
              { "actor" => { "login" => "alice" }, "createdAt" => "2026-01-11T00:00:00Z" },
              { "actor" => { "login" => "bob" }, "createdAt" => "2026-01-12T00:00:00Z" },
            ], "pageInfo" => { "hasNextPage" => false }
          } },
          { "createdAt" => "2026-01-01T00:00:00Z", "author" => { "login" => "carol" }, "timelineItems" => {
            "nodes" => [
              { "actor" => { "login" => "bob" }, "createdAt" => "2026-01-15T00:00:00Z",
                "closer" => { "__typename" => "PullRequest", "mergedBy" => { "login" => "alice" } } },
              { "actor" => { "login" => "bob" }, "createdAt" => "2026-01-16T00:00:00Z",
                "closer" => { "__typename"             => "Commit",
                              "associatedPullRequests" => { "nodes" => [{ "merged" => true }] } } },
              { "actor" => { "login" => "bob" }, "createdAt" => "2026-02-01T00:00:00Z" },
            ], "pageInfo" => { "hasNextPage" => false }
          } },
        ], "pageInfo" => { "hasNextPage" => false }
      } })
    end

    expect(command.closed_issue_counts("Homebrew/brew", from: "2026-01-01", to: "2026-02-01")).to eq("alice" => 1)
  end

  context "when creation dates reach the reporting period end" do
    sig { returns(T::Hash[String, T::Boolean]) }
    let(:pagination) do
      command = described_class.new([])
      pagination = { "hasNextPage" => true }
      allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
        pagination.replace(block.call("repository" => { "issues" => {
          "nodes"    => [{ "createdAt" => "2026-02-01T00:00:00Z" }],
          "pageInfo" => { "hasNextPage" => true, "endCursor" => "more" },
        } }))
      end
      command.closed_issue_counts("Homebrew/brew", from: "2026-01-01", to: "2026-02-01")
      pagination
    end

    it "stops fetching issues" do
      expect(pagination).to eq("hasNextPage" => false)
    end
  end

  context "for Maintainer tenure" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new(["--maintainer-report-csv=2026-1"]) }

    sig { returns(Pathname) }
    def repository_path = Pathname("/Homebrew/brew")

    before do
      git_log_format = [
        Homebrew::DevCmd::Contributions::GIT_LOG_COMMIT_HASH_FORMAT,
        Homebrew::DevCmd::Contributions::GIT_LOG_COMMITTER_DATE_SHORT_FORMAT,
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)
      allow(Utils).to receive(:safe_popen_read).and_return("")
      allow(Utils).to receive(:safe_popen_read)
        .with(Utils::Git.git, "-C", repository_path, "log", "quarter-end-ref", "--fixed-strings",
              "-SAlice", "--format=#{git_log_format}", "--", "README.md")
        .and_return("first-mention#{Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR}2020-01-02\n")
      allow(Utils).to receive(:safe_popen_read)
        .with(Utils::Git.git, "-C", repository_path, "show", "first-mention:README.md")
        .and_return("Homebrew was created by Alice.\n")
      allow(command).to receive(:system_command)
        .with(Utils::Git.git, args: ["-C", repository_path, "show", "first-mention^:README.md"], print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: ""))
    end

    it "uses the first README mention" do
      expect(command.maintainer_since(repository_path, "quarter-end-ref", "alice", "Alice")).to eq("2020-01-02")
    end

    it "is unknown for someone the README never mentioned" do
      expect(command.maintainer_since(repository_path, "quarter-end-ref", "bob", "Bob")).to be_nil
    end
  end

  context "with historical Maintainer lists" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new(["--maintainer-report-csv=2025-3"]) }

    it "uses current usernames" do
      repository_path = Pathname("/Homebrew/brew")
      repository_refs = { "Homebrew/brew" => [repository_path, "origin/HEAD"] }
      stub_quarter_end_readme(<<~MARKDOWN)
        Homebrew's maintainers are [Branch Vincent](https://github.com/branchvincent) and [Bob](https://github.com/bob).
        Former maintainers include [Carol](https://github.com/carol).
      MARKDOWN
      allow(command).to receive(:maintainer_since).and_return("2020-01-02")

      expect(command.maintainer_report_users(repository_refs, "2025-09-01")).to eq([
        { "branchv" => "Branch Vincent", "bob" => "Bob" }, {}, { "branchv" => "2020-01-02", "bob" => "2020-01-02" }
      ])
    end
  end

  context "with a requested maintainer report user" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--maintainer-report-csv=2025-3", "--user=ALICE"]) }

    sig { returns(Pathname) }
    def repository_path = Pathname("/Homebrew/brew")

    before do
      stub_quarter_end_readme(<<~MARKDOWN)
        Homebrew's [Lead Maintainers](url) are [Alice](https://github.com/Alice).
        Homebrew's other Maintainers are [Bob](https://github.com/bob).
      MARKDOWN
      allow(command).to receive(:maintainer_since)
        .with(repository_path, "quarter-end-ref", "Alice", "Alice")
        .and_return("2020-01-02")
    end

    it "filters historical maintainers", :aggregate_failures do
      repository_refs = { "Homebrew/brew" => [repository_path, "origin/HEAD"] }
      expect do
        expect(command.maintainer_report_users(repository_refs, "2025-09-01")).to eq([
          { "Alice" => "Alice" }, { "alice" => true }, { "Alice" => "2020-01-02" }
        ])
      end.to output("Scanning contributions for 1 maintainer...\n").to_stderr
    end
  end

  context "with an unresolved maintainer email" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--maintainer-report-csv=2025-3", "--user=alice@example.com"]) }

    before do
      stub_quarter_end_readme("Homebrew's maintainers are [Alice](https://github.com/alice).\n")
      allow(command).to receive(:github_username_for).with("alice@example.com", to: "2025-09-01")
    end

    it "reports an identity error" do
      repository_refs = { "Homebrew/brew" => [Pathname("/Homebrew/brew"), "origin/HEAD"] }
      expect { command.maintainer_report_users(repository_refs, "2025-09-01") }
        .to raise_error(SystemExit)
        .and output(/Could not resolve GitHub usernames for: alice@example\.com/).to_stderr
    end
  end

  context "with a username resolved from an email" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) do
      described_class.new([
        "--maintainer-report-csv=2025-3",
        "--user=39449589+alice@users.noreply.github.com",
      ])
    end

    sig { returns(Pathname) }
    def repository_path = Pathname("/Homebrew/brew")

    it "filters maintainer reports by username" do
      repository_refs = { "Homebrew/brew" => [repository_path, "origin/HEAD"] }
      stub_quarter_end_readme("Homebrew's maintainers are [Alice](https://github.com/alice).\n")
      allow(command).to receive(:maintainer_since).with(repository_path, "quarter-end-ref", "alice", "Alice")
                                                  .and_return("2020-01-02")

      expect(command.maintainer_report_users(repository_refs, "2025-09-01")).to eq([
        { "alice" => "Alice" }, {}, { "alice" => "2020-01-02" }
      ])
    end
  end

  context "with requested users" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) do
      described_class.new([
        "--maintainer-report-csv=2025-3",
        "--user=bob,carol,dave",
      ])
    end

    it "reports only those missing from the quarter-end Maintainer list" do
      repository_refs = { "Homebrew/brew" => [Pathname("/Homebrew/brew"), "origin/HEAD"] }
      stub_quarter_end_readme("Homebrew's maintainers are [Bob](https://github.com/bob).\n")

      expect { command.maintainer_report_users(repository_refs, "2025-09-01") }
        .to raise_error(SystemExit)
        .and output(<<~EOS).to_stderr
          Error: Not listed as Maintainers at the end of the reporting period: carol and dave.
        EOS
    end
  end

  it "rejects empty maintainer report user values", :aggregate_failures do
    command = described_class.new(["--maintainer-report-csv=2025-3", "--user=alice,,bob"])

    expect(Utils::GemSetup).not_to receive(:install_bundler_gems!)
    expect { command.run }
      .to raise_error(SystemExit)
      .and output(/`--user` must not contain empty values/).to_stderr
  end

  context "when reporting activity criteria" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--maintainer-report-csv=2026-1"]) }

    sig { returns(String) }
    let(:csv) do
      <<~CSV
        username,name,since,tenure days,brew merged,brew first approvals,brew issues closed,brew total,core merged,core approvals,core issues closed,core total,cask merged,cask approvals,cask issues closed,cask total,total,maintainer met,lead met,maintainer exempt,capped,role,potential new role
        bob,Bob,2022-03-01,1461,25,0,0,25,24,1,0,25,0,0,451,451,501,true,true,false,false,Maintainer,Maintainer
        alice,Alice,2024-03-01,730,4,1,45,50,0,0,0,0,0,0,0,0,50,true,false,false,false,Lead Maintainer,Lead Maintainer
      CSV
    end

    before do
      no_activity = { merged_pr_merger: 0, approved_pr_review: 0, closed_issue: 0 }
      results = {
        "alice" => {
          "Homebrew/brew"          => {
            merged_pr_merger: 4, approved_pr_review: 1, closed_issue: 45,
            merged_pr_author: 500, merged_pr: 500, coauthor: 500
          },
          "Homebrew/homebrew-core" => no_activity,
          "Homebrew/homebrew-cask" => no_activity,
        },
        "bob"   => {
          "Homebrew/brew"          => {
            merged_pr_merger: 25, approved_pr_review: 0, closed_issue: 0
          },
          "Homebrew/homebrew-core" => {
            merged_pr_merger: 24, approved_pr_review: 1, closed_issue: 0
          },
          "Homebrew/homebrew-cask" => no_activity.merge(closed_issue: 451),
        },
      }

      repository_refs = stub_contribution_repositories(command)
      allow(Utils).to receive(:safe_popen_read).and_return("")
      stub_quarter_end_readme(<<~MARKDOWN, date: "2026-02-28")
        Homebrew's [Lead Maintainers](url) are [Alice](https://github.com/alice).
        Homebrew's other Maintainers are [Bob](https://github.com/bob).
      MARKDOWN
      allow(command).to receive(:scan_contributions)
        .with("Homebrew", Homebrew::DevCmd::Contributions::PRIMARY_REPOS, repository_refs,
              { "alice" => "Alice", "bob" => "Bob" }, from: "2025-12-01", to: "2026-03-01",
              skip_reviews_if_lead_met: true, progress: true).and_return(results)
      { "alice" => "2024-03-01", "bob" => "2022-03-01" }.each do |user, since|
        allow(command).to receive(:maintainer_since)
          .with(Pathname("/Homebrew/brew"), "quarter-end-ref", user, user.capitalize)
          .and_return(since)
      end
      allow(File).to receive(:write)
    end

    sig { params(reports: T::Array[T::Hash[String, T::Array[T::Boolean]]], expected_csv: String).void }
    def expect_activity_report(reports, expected_csv)
      allow(command).to receive(:previous_maintainer_reports).with("2025-12-01").and_return(reports)
      expect(File).to receive(:write).with("brew-contributions-2025-12-01-to-2026-03-01.csv", expected_csv)

      expect { command.run }.to output(expected_csv).to_stdout.and output(<<~EOS).to_stderr
        Maintainer report dates: 2025-12-01-to-2026-03-01
        Scanning contributions for 2 maintainers...
      EOS
    end

    it "reports potential role changes with historical reports", :aggregate_failures do
      history = [
        { "alice" => [true, true], "bob" => [true, false] },
        { "alice" => [true, true], "bob" => [true, true] },
        { "alice" => [true, true], "bob" => [true, true] },
      ]
      expect_activity_report(history, csv)
    end

    it "omits potential role changes without historical reports", :aggregate_failures do
      expect_activity_report([], csv.gsub(/,[^,\n]*$/, ""))
    end
  end

  context "with contiguous reports" do
    sig { returns(T::Array[T::Hash[String, [T::Boolean, T::Boolean]]]) }
    let(:reports) do
      command = described_class.new(["--maintainer-report-csv=2026-1"])

      Dir.chdir(mktmpdir) do
        {
          "2025-09-01-to-2025-12-01" => [25, 25],
          "2025-06-01-to-2025-09-01" => [50, 0],
          "2025-03-01-to-2025-06-01" => [0, 0],
        }.each do |dates, totals|
          Pathname("brew-contributions-#{dates}.csv")
            .write("username,brew first approvals,brew total,core total,cask total\nAlice,0,#{totals.join(",")},0\n")
        end

        command.previous_maintainer_reports("2025-12-01")
      end
    end

    it "reads full reports for the three preceding quarters" do
      expect(reports).to eq([
        { "alice" => [true, true] },
        { "alice" => [true, false] },
        { "alice" => [false, false] },
      ])
    end
  end

  describe "activity thresholds" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--maintainer-report-csv=2026-1"]) }

    it "checks the 40 overall and 20 per-repository boundaries" do
      reports = Dir.chdir(mktmpdir) do
        Pathname("brew-contributions-2025-12-01-to-2026-03-01.csv").write(<<~CSV)
          username,brew first approvals,brew total,core total,cask total
          below,0,19,20,0
          single,0,40,0,0
          lead,0,20,20,0
          uneven,0,21,19,0
        CSV
        command.maintainer_activity_report("2025-12-01", "2026-03-01")
      end

      expect(reports).to eq("below" => [false, false], "single" => [true, false],
                            "lead" => [true, true], "uneven" => [true, false])
    end
  end

  it "warns when the immediately preceding report is unavailable", :aggregate_failures do
    command = described_class.new(["--maintainer-report-csv=2026-1"])

    expect do
      expect(Dir.chdir(mktmpdir) { command.previous_maintainer_reports("2025-12-01") }).to be_empty
    end.to output(<<~EOS).to_stderr
      Warning: Could not find brew-contributions-2025-09-01-to-2025-12-01.csv; omitting the potential new role column.
    EOS
  end

  context "with monthly and quarterly reports" do
    sig { returns(T::Array[T::Hash[String, [T::Boolean, T::Boolean]]]) }
    let(:reports) do
      command = described_class.new(["--maintainer-report-csv", "--from=2026-12-01", "--to=2027-01-01"])
      Dir.chdir(mktmpdir) do
        [9, 10, 11].each do |month|
          from = Date.new(2026, month, 1)
          Pathname("brew-contributions-#{from}-to-#{from.next_month}.csv")
            .write("username,brew first approvals,brew total,core total,cask total,maintainer met,lead met\n" \
                   "Alice,0,10,10,0,false,false\n")
        end
        Pathname("brew-contributions-2026-06-01-to-2026-09-01.csv")
          .write("username,brew first approvals,brew total,core total,cask total\nAlice,0,50,0,0\n")
        Pathname("brew-contributions-2026-03-01-to-2026-06-01.csv")
          .write("username,brew first approvals,brew total,core total,cask total\nAlice,0,0,0,0\n")
        command.previous_maintainer_reports("2026-12-01")
      end
    end

    it "combines monthly counts into quarterly activity" do
      expect(reports).to eq([
        { "alice" => [true, true] }, { "alice" => [true, false] }, { "alice" => [false, false] }
      ])
    end
  end

  context "with monthly reports" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) do
      described_class.new(["--maintainer-report-csv", "--from=2026-11-01", "--to=2026-12-01"])
    end

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(command).to receive_messages(
        prepare_contribution_repositories: {},
        maintainer_report_users:           [
          { "alice" => "Alice" }, { "alice" => true }, { "alice" => "2020-01-01" }
        ],
        scan_contributions:                {
          "alice" => Homebrew::DevCmd::Contributions::PRIMARY_REPOS.to_h do |repository|
            cask_repository = repository == "Homebrew/homebrew-cask"
            count = cask_repository ? 0 : 5
            [repository, { merged_pr_merger: count, approved_pr_review: 0, closed_issue: 0 }]
          end,
        },
      )
      allow(command).to receive(:previous_maintainer_reports)
        .with("2026-09-01")
        .and_return([{ "alice" => [false, false] }])
    end

    context "when exempting Maintainers" do
      before do
        allow(command).to receive_messages(args: described_class.new(
          ["--maintainer-report-csv", "--from=2026-11-01", "--to=2026-12-01", "--maintainer-exempt=BRANCHVINCENT"],
        ).args, maintainer_report_users: [
          { "branchv" => "Branch" }, {}, { "branchv" => "2020-01-01" }
        ], scan_contributions: {
          "branchv" => Homebrew::DevCmd::Contributions::PRIMARY_REPOS.to_h do |repository|
            [repository, { merged_pr_merger: 0, approved_pr_review: 0, closed_issue: 0 }]
          end,
        })
      end

      it "normalises former usernames" do
        report = Dir.chdir(mktmpdir) do
          command.run
          CSV.read("brew-contributions-2026-11-01-to-2026-12-01.csv", headers: true).grep(CSV::Row).first
        end

        expect(report&.values_at("maintainer exempt", "potential new role")).to eq(["true", "Maintainer"])
      end
    end

    it "warns about unmatched exemptions without blocking historical or filtered reports" do
      allow(command).to receive(:args).and_return(described_class.new(
        ["--maintainer-report-csv", "--from=2026-11-01", "--to=2026-12-01", "--maintainer-exempt=andrew"],
      ).args)

      expect { Dir.chdir(mktmpdir) { command.run } }
        .to output(/Exempt usernames not listed in this maintainer report: andrew/).to_stderr
    end

    context "without inventing qualifying activity" do
      before do
        allow(command).to receive_messages(args: described_class.new(
          ["--maintainer-report-csv", "--from=2026-11-01", "--to=2026-12-01", "--maintainer-exempt=ALICE"],
        ).args, maintainer_report_users: [
          { "alice" => "Alice" }, {}, { "alice" => "2020-01-01" }
        ])
      end

      sig { returns(T.nilable(CSV::Row)) }
      let(:report) do
        Dir.chdir(mktmpdir) do
          command.run
          CSV.read("brew-contributions-2026-11-01-to-2026-12-01.csv", headers: true).grep(CSV::Row).first
        end
      end

      it "retains exempt Maintainers" do
        expect(report&.values_at("maintainer exempt", "maintainer met", "lead met", "potential new role"))
          .to eq(["true", nil, nil, "Maintainer"])
      end
    end

    context "with a monthly report" do
      sig { returns(T.nilable(CSV::Row)) }
      let(:report) do
        Dir.chdir(mktmpdir) do
          [9, 10].each do |month|
            from = Date.new(2026, month, 1)
            Pathname("brew-contributions-#{from}-to-#{from.next_month}.csv")
              .write("username,brew first approvals,brew total,core total,cask total\nAlice,0,10,10,0\n")
          end
          command.run
          CSV.read("brew-contributions-2026-11-01-to-2026-12-01.csv", headers: true).grep(CSV::Row).first
        end
      end

      it "writes one month of counts but assesses a complete quarter" do
        expect(report&.values_at("total", "maintainer met", "lead met", "potential new role"))
          .to eq(["10", "true", "true", "Lead Maintainer"])
      end
    end

    it "omits recommendations when a month of the assessment quarter is missing" do
      report = Dir.chdir(mktmpdir) do
        command.run
        CSV.read("brew-contributions-2026-11-01-to-2026-12-01.csv", headers: true).grep(CSV::Row).first
      end

      expect(report&.headers).not_to include("potential new role")
    end

    context "with an incomplete quarter" do
      sig { returns(T.nilable(CSV::Row)) }
      let(:report) do
        Dir.chdir(mktmpdir) do
          Pathname("brew-contributions-2026-06-01-to-2026-09-01.csv")
            .write("username,brew first approvals,brew total,core total,cask total\nalice,0,25,25,0\n")
          command.run
          CSV.read("brew-contributions-2026-09-01-to-2026-10-01.csv", headers: true).grep(CSV::Row).first
        end
      end

      before do
        allow(command).to receive(:args)
          .and_return(described_class.new(["--maintainer-report-csv", "--from=2026-09-01", "--to=2026-10-01"]).args)
        allow(command).to receive(:previous_maintainer_reports).with("2026-06-01")
                                                               .and_return([{ "alice" => [false, false] }])
      end

      it "uses the latest completed quarter" do
        expect(report&.values_at("total", "maintainer met", "lead met", "potential new role"))
          .to eq(["10", "true", "true", "Lead Maintainer"])
      end
    end

    context "without counting overlapping monthly reports twice" do
      sig { returns(T.nilable(CSV::Row)) }
      let(:report) do
        args = ["--maintainer-report-csv", "--from=2026-11-24", "--to=2026-12-01"]
        allow(command).to receive(:args).and_return(described_class.new(args).args)
        Dir.chdir(mktmpdir) do
          (Date.new(2026, 9, 1)...Date.new(2026, 11, 24)).step(7) do |from|
            end_date = from + 7
            Pathname("brew-contributions-#{from}-to-#{end_date}.csv")
              .write("username,brew first approvals,brew total,core total,cask total\nalice,0,1,1,0\n")
          end
          Pathname("brew-contributions-2026-11-01-to-2026-12-01.csv")
            .write("username,brew first approvals,brew total,core total,cask total\nalice,0,50,50,0\n")
          command.run
          CSV.read("brew-contributions-2026-11-24-to-2026-12-01.csv", headers: true).grep(CSV::Row).first
        end
      end

      it "combines weekly reports" do
        expect(report&.values_at("total", "maintainer met", "lead met", "potential new role"))
          .to eq(%w[10 false false None])
      end
    end

    context "with monthly requirements" do
      sig { returns(T.nilable(CSV::Row)) }
      let(:report) do
        Dir.chdir(mktmpdir) do
          command.run
          CSV.read("brew-contributions-2026-11-01-to-2026-12-01.csv", headers: true).grep(CSV::Row).first
        end
      end

      before do
        stub_const("Homebrew::DevCmd::Contributions::ACTIVITY_PERIOD_MONTHS", 1)
        allow(command).to receive(:previous_maintainer_reports).with("2026-11-01")
                                                               .and_return([{ "alice" => [false, false] }])
      end

      it "assesses them independently of the reporting dates" do
        expect(report&.values_at("total", "maintainer met", "lead met", "potential new role"))
          .to eq(%w[10 false false None])
      end
    end

    context "with a Markdown summary" do
      # Keep each Sorbet signature with its let declaration.
      # rubocop:disable RSpec/ScatteredLet
      sig { returns(Homebrew::DevCmd::Contributions) }
      let(:command) do
        described_class.new(["--maintainer-report-csv", "--from=2026-10-01", "--to=2026-11-01"])
      end

      sig { returns(T::Hash[String, String]) }
      let(:reports) do
        {
          "2026-06-01-to-2026-09-01" => "alice,0,25,25,0,false",
          "2026-09-01-to-2026-10-01" => "alice,0,10,10,0,false",
        }
      end

      sig { returns(String) }
      let(:summary) do
        Dir.chdir(mktmpdir) do
          reports.each do |dates, row|
            Pathname("brew-contributions-#{dates}.csv")
              .write("username,brew first approvals,brew total,core total,cask total,capped\n#{row}\n")
          end
          command.run
          File.read(Dir["brew-contributions-*.md"].fetch(0))
        end
      end
      # rubocop:enable RSpec/ScatteredLet

      before do
        allow(command).to receive(:previous_maintainer_reports).with("2026-06-01").and_return([])
      end

      it "summarises completed-quarter activity and current-quarter numerical gaps" do
        completed_quarter = <<~MARKDOWN
          ### Latest completed quarter: 2026-06-01 through 2026-08-31

          - Maintainer activity: **1/1 met**; 0 unknown.
          - Lead activity (Lead Maintainers): **1/1 met**; 0 unknown.

          ### Current quarter: 2026-09-01 through 2026-11-30
        MARKDOWN
        current_quarter = <<~MARKDOWN
          Progress through 2026-10-31; the quarter is still in progress.

          - Maintainer activity: **0/1 met**; 0 unknown.
          - Lead activity (Lead Maintainers): **0/1 met**; 0 unknown.

          | Maintainer | Brew | Core | Cask | Total | Numerical gap |
          | --- | ---: | ---: | ---: | ---: | --- |
        MARKDOWN
        current_quarter_gap = "| alice | 15 | 15 | 0 | 30 | 10 more for Maintainer activity; " \
                              "Lead: reach 20 in 2 more repositories (brew: 5 more, core: 5 more, cask: 20 more) |"

        expect(summary).to include(completed_quarter)
          .and include(current_quarter)
          .and include(current_quarter_gap)
      end

      it "marks numerical gaps as lower bounds when any report in the quarter is capped" do
        reports["2026-09-01-to-2026-10-01"] = "alice,0,10,10,0,true"

        expect(summary).to include("cask: 20 more); capped counts are lower bounds |")
      end

      it "names exempt Maintainers only when they are below the Maintainer threshold" do
        allow(command).to receive(:args).and_return(described_class.new(
          ["--maintainer-report-csv", "--from=2026-10-01", "--to=2026-11-01", "--maintainer-exempt=alice"],
        ).args)

        expect(summary.scan(/^- Maintainer activity: .*$/))
          .to eq(["- Maintainer activity: **1/1 met**; 0 unknown.",
                  "- Maintainer activity: **0/0 met**; 0 unknown; exempt: alice."])
      end

      it "reports incomplete individual history as unknown" do
        reports["2026-09-01-to-2026-10-01"] = "bob,0,10,10,0,false"

        expect(summary).to include("| alice | unknown | unknown | unknown | unknown | Incomplete history |")
      end

      it "reports activity as unknown without contiguous reports" do
        reports.delete("2026-09-01-to-2026-10-01")

        expect(summary).to include(<<~MARKDOWN)
          Progress through 2026-10-31; the quarter is still in progress.

          Activity is unknown without contiguous reports for this period.
        MARKDOWN
      end

      it "normalises ISO 8601 dates before comparing reporting periods" do
        allow(command).to receive(:args).and_return(described_class.new(
          ["--maintainer-report-csv", "--from=20261001", "--to=+2026-11-01"],
        ).args)

        expect(summary).to include(<<~MARKDOWN)
          Progress through 2026-10-31; the quarter is still in progress.

          - Maintainer activity: **0/1 met**; 0 unknown.
        MARKDOWN
      end

      it "omits current-quarter progress once the reporting quarter is complete" do
        allow(command).to receive(:args).and_return(described_class.new(
          ["--maintainer-report-csv", "--from=2026-11-01", "--to=2026-12-01"],
        ).args)
        reports["2026-10-01-to-2026-11-01"] = "alice,0,10,10,0,false"

        expect(summary).not_to include("### Current quarter")
      end
    end
  end

  context "with potential roles" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--maintainer-report-csv=2026-1"]) }

    sig { returns(Date) }
    let!(:period_end) { Date.new(2026, 3, 1) }

    it "applies multi-quarter activity requirements" do
      maintainer_since = Date.new(2022, 3, 1)
      previous_reports = [
        {
          "promoted" => [true, true], "not_promoted" => [true, true],
          "demoted" => [true, false], "removed" => [false, false], "incomplete" => [true, true]
        },
        { "promoted" => [true, true], "not_promoted" => [true, false], "incomplete" => [true, true] },
        { "promoted" => [true, true], "not_promoted" => [true, true] },
      ]

      expect({
        "promoted"     => ["Maintainer", [true, true]],
        "not_promoted" => ["Maintainer", [true, true]],
        "demoted"      => ["Lead Maintainer", [true, false]],
        "removed"      => ["Maintainer", [false, false]],
        "incomplete"   => ["Maintainer", [true, true]],
      }.to_h do |user, (role, activity)|
        [user.to_sym, command.potential_maintainer_role(
          user, role, maintainer_since_date: maintainer_since, period_end:, activity:, previous_reports:
        )]
      end).to eq(
        promoted:     "Lead Maintainer",
        not_promoted: "Maintainer",
        demoted:      "Maintainer",
        removed:      "None",
        incomplete:   nil,
      )
    end
  end

  context "without overwriting the full report" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) do
      described_class.new([
        "--maintainer-report-csv=2026-1",
        "--user=BOB,39449589+alice@users.noreply.github.com",
      ])
    end

    sig { returns(String) }
    def csv = "filtered maintainer report\n"

    before do
      no_contributions = {
        merged_pr_merger: 0, approved_pr_review: 0, closed_issue: 0
      }
      results = {
        "bob"   => Homebrew::DevCmd::Contributions::PRIMARY_REPOS.to_h do |repository|
          [repository, no_contributions]
        end,
        "Alice" => Homebrew::DevCmd::Contributions::PRIMARY_REPOS.to_h do |repository|
          [repository, no_contributions]
        end,
      }

      repository_refs = stub_contribution_repositories(command)
      allow(command).to receive(:maintainer_report_users).with(repository_refs, "2026-03-01").and_return([
        { "bob" => "Bob", "Alice" => "Alice" },
        {},
        { "bob" => "2020-01-02", "Alice" => "2020-01-02" },
      ])
      allow(command).to receive(:scan_contributions)
        .with("Homebrew", Homebrew::DevCmd::Contributions::PRIMARY_REPOS, repository_refs,
              { "bob" => "Bob", "Alice" => "Alice" }, from: "2025-12-01", to: "2026-03-01",
              skip_reviews_if_lead_met: true, progress: true)
        .and_return(results)
      allow(command).to receive(:generate_maintainer_report_csv).and_return(csv)
    end

    it "writes filtered maintainer reports", :aggregate_failures do
      expect(File).to receive(:write).with("brew-contributions-2025-12-01-to-2026-03-01-alice-bob.csv", csv)
      expect(File).to receive(:write).with("brew-contributions-2025-12-01-to-2026-03-01-alice-bob.md", String)

      expect { command.run }
        .to output(csv).to_stdout.and output("Maintainer report dates: 2025-12-01-to-2026-03-01\n").to_stderr
    end
  end

  context "for non-Maintainers" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) do
      described_class.new([
        "--user=alice", "--repositories=Homebrew/brew", "--from=2026-01-01", "--to=2026-02-01", "--csv"
      ])
    end

    before do
      repository_refs = { "Homebrew/brew" => [Pathname("/Homebrew/brew"), "origin/HEAD"] }
      results = { "alice" => { "Homebrew/brew" => {
        merged_pr_author: 1, merged_pr_merger: 0, merged_pr: 1, approved_pr_review: 2, coauthor: 3
      } } }

      allow(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["contributions"])
      allow(command).to receive(:prepare_contribution_repositories).with(["Homebrew/brew"], required: false)
                                                                   .and_return(repository_refs)
      allow(command).to receive(:scan_contributions)
        .with("Homebrew", ["Homebrew/brew"], repository_refs, { "alice" => "alice" },
              from: "2026-01-01", to: "2026-02-01", skip_reviews_if_lead_met: false, progress: false)
        .and_return(results)
    end

    it "uses the shared Git scanner" do
      expect do
        command.run
      end.to output(<<~CSV).to_stdout.and output(/alice contributed.*6 times \(total\)/).to_stderr
        username,repo,authored,merged,PRs,reviews,coauthored,total
        alice,all,1,0,1,2,3,6
      CSV
    end
  end

  context "with no matching requested repositories as lower bounds" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) do
      described_class.new([
        "--user=alice", "--repositories=Homebrew/brew", "--from=2026-01-01", "--to=2026-02-01"
      ])
    end

    before do
      repository_refs = { "Homebrew/brew" => [Pathname("/Homebrew/brew"), "origin/HEAD"] }
      results = { "alice" => { "Homebrew/brew" => {
        merged_pr_author: 0, merged_pr_merger: 0, merged_pr: 0, approved_pr_review: 0, coauthor: 0,
        merged_pr_author_hit_cap: 1
      } } }

      allow(command).to receive(:prepare_contribution_repositories).with(["Homebrew/brew"], required: false)
                                                                   .and_return(repository_refs)
      allow(command).to receive(:scan_contributions)
        .with("Homebrew", ["Homebrew/brew"], repository_refs, { "alice" => "alice" },
              from: "2026-01-01", to: "2026-02-01", skip_reviews_if_lead_met: false, progress: false)
        .and_return(results)
    end

    it "marks capped merged-PR searches" do
      expect { command.run }.to output(/alice contributed >=0 times \(total\)/).to_stdout
    end
  end

  context "with a November reporting period" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice"]) }

    sig { returns(Pathname) }
    def repository_path = Pathname("/Homebrew/brew")

    before do
      allow(GitHub).to receive_messages(search_issues: [], search_approved_pull_requests_in_user_or_organisation: [])
    end

    sig { returns([String, T::Array[String], T::Hash[String, [Pathname, String]], T::Hash[String, String]]) }
    let(:args) do
      ["Homebrew", ["Homebrew/brew"], { "Homebrew/brew" => [repository_path, "origin/HEAD"] }, { "alice" => "alice" }]
    end

    it "bounds local Git history by whole UTC days" do
      expect(Utils).to receive(:safe_popen_read)
        .with(Utils::Git.git, "-C", repository_path, "log", "origin/HEAD", "--since=2026-11-01T00:00:00Z",
              "--before=2026-11-30T23:59:59Z", anything)
        .and_return("")
      command.scan_contributions(*args, from: "2026-11-01", to: "2026-12-01", skip_reviews_if_lead_met: false,
                                        progress: false)
    end
  end

  context "with an untapped repository" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--user=alice", "--repositories=Homebrew/untapped"]) }

    sig { returns(String) }
    def repository = "Homebrew/untapped"

    before { allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation).and_return([]) }

    it "uses merge dates for repositories without local Git history", :aggregate_failures do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" }])
      expect(scan_repository(command, repository, local: false).fetch("alice").fetch(repository))
        .to eq(merged_pr_author: 1, merged_pr_merger: 0, merged_pr: 1, approved_pr_review: 0, coauthor: 0)
    end

    it "counts no merged PRs when GitHub cannot search for the author", :aggregate_failures do
      allow(GitHub).to receive(:search_issues)
        .and_raise(GitHub::API::ValidationFailedError.new("Validation Failed", []))

      expect do
        expect(scan_repository(command, repository, local: false).fetch("alice").fetch(repository))
          .to eq(empty_contributions)
      end.to output(/Couldn't search GitHub for PRs authored by alice\. Their profile might be private\./).to_stderr
    end
  end

  context "with merged pull requests across repositories" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice", "--repositories=Homebrew/brew,Homebrew/homebrew-core"]) }

    before { allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation).and_return([]) }

    sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
    let(:results) do
      repositories = %w[Homebrew/brew Homebrew/homebrew-core]
      command.scan_contributions(
        "Homebrew",
        repositories,
        {},
        { "alice" => "alice" },
        from:                     "2026-01-01",
        to:                       "2026-02-01",
        skip_reviews_if_lead_met: false,
        progress:                 false,
      )
    end

    it "distributes organisation-wide merged PR searches by repository", :aggregate_failures do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/Homebrew/homebrew-core" }])
      expect(results.fetch("alice").transform_values { |counts| counts.fetch(:merged_pr_author) })
        .to eq("Homebrew/brew" => 0, "Homebrew/homebrew-core" => 1)
    end
  end

  context "with a capped organisation-wide search for merged pull requests" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice"]) }

    sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
    let(:results) { scan_primary_repositories(command, primary_repository_refs) }

    sig { returns(T::Hash[Symbol, String]) }
    def filters = { is: "merged", author: "alice", merged: "2025-12-01..2026-02-28" }

    before do
      cask_prs = Array.new(100) do |index|
        { "number" => index, "repository_url" => "#{GitHub::API_URL}/repos/Homebrew/homebrew-cask" }
      end
      allow(Utils).to receive(:safe_popen_read).and_return("brew", "core", "cask")
      allow(command).to receive(:parse_git_log) { { "alice" => empty_contributions } }
      allow(GitHub).to receive(:search_issues).with("", user: "Homebrew", **filters).and_return(cask_prs)
      allow(GitHub).to receive(:search_issues)
        .with("", repo: "Homebrew/brew", **filters)
        .and_return(Array.new(25) { |index| { "number" => index + 100 } })
    end

    it "scopes the follow-up search to brew", :aggregate_failures do
      expect(GitHub).to receive(:search_issues).with("", user: "Homebrew", **filters).once
      expect(GitHub).to receive(:search_issues).with("", repo: "Homebrew/brew", **filters).once
      expect(GitHub).not_to receive(:search_approved_pull_requests_in_user_or_organisation)
      results
    end

    it "counts both searches" do
      expect(results.fetch("alice").transform_values { |counts| counts.fetch(:merged_pr_author) })
        .to eq("Homebrew/brew" => 25, "Homebrew/homebrew-core" => 0, "Homebrew/homebrew-cask" => 100)
    end
  end

  context "with a username resolved by email" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice@example.com", "--repositories=Homebrew/untapped"]) }

    sig { returns(String) }
    def repository = "Homebrew/untapped"

    sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
    let(:results) { scan_repository(command, repository, username: "alice@example.com", local: false) }

    before do
      allow(GitHub).to receive(:search).with("users", "\"alice@example.com\" in:email")
                                       .and_return({ "items" => [{ "login" => "alice" }] })
      allow(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" }])
      allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation)
        .with("Homebrew", "alice", from: "2026-01-01", to: "2026-01-31")
        .and_return([])
    end

    it "searches for merges by username" do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" }])
      results
    end

    it "searches for reviews by username" do
      expect(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation)
        .with("Homebrew", "alice", from: "2026-01-01", to: "2026-01-31")
        .and_return([])
      results
    end

    it "attributes contributions to the requested email" do
      expect(results.fetch("alice@example.com").fetch(repository))
        .to eq(merged_pr_author: 1, merged_pr_merger: 0, merged_pr: 1, approved_pr_review: 0, coauthor: 0)
    end
  end

  it "uses the username embedded in a GitHub no-reply email address", :aggregate_failures do
    command = described_class.new(["--user=39449589+krehel@users.noreply.github.com"])

    expect(GitHub).not_to receive(:search)
    expect(command.github_username_for("39449589+krehel@users.noreply.github.com", to: "2026-02-01"))
      .to eq("krehel")
  end

  context "with squash merges in the Git log" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice", "--repositories=Homebrew/homebrew-core"]) }

    sig { returns(String) }
    def repository = "Homebrew/homebrew-core"

    sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
    let(:results) { scan_repository(command, repository) }

    before do
      git_counts = { merged_pr_author: 1, merged_pr_merger: 0, merged_pr: 1, approved_pr_review: 0, coauthor: 0 }
      allow(Utils).to receive(:safe_popen_read).and_return("git log")
      allow(command).to receive(:parse_git_log).and_return("alice" => git_counts)
      allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation).and_return([])
    end

    it "counts authored squash-merged PRs in repositories with local Git history", :aggregate_failures do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([
          { "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" },
          { "number" => 124, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" },
        ])
      expect(results.fetch("alice").fetch(repository))
        .to eq(merged_pr_author: 2, merged_pr_merger: 0, merged_pr: 2, approved_pr_review: 0, coauthor: 0)
    end
  end

  context "with a self-merged pull request" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--user=alice", "--repositories=Homebrew/homebrew-core"]) }

    sig { returns(String) }
    def repository = "Homebrew/homebrew-core"

    before do
      separator = Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR
      merge = [
        "merge", "base pull-request", "Alice", "alice@example.com", "Alice", "alice@example.com",
        "Merge pull request #123 from alice/topic"
      ].join(separator)
      pull_request = [
        "pull-request", "base", "Alice", "alice@example.com", "Alice", "alice@example.com", "Change something"
      ].join(separator)
      git_log = [merge, pull_request, ""].join(Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR)
      allow(Utils).to receive(:safe_popen_read).and_return(git_log)
      allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation).and_return([])
    end

    it "counts a self-merged PR once", :aggregate_failures do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" }])
      expect(scan_repository(command, repository, name: "Alice").fetch("alice").fetch(repository))
        .to eq(merged_pr_author: 1, merged_pr_merger: 1, merged_pr: 1, approved_pr_review: 0, coauthor: 0)
    end
  end

  context "with a commit authored by the test bot" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--user=alice", "--repositories=Homebrew/homebrew-core"]) }

    sig { returns(String) }
    def repository = "Homebrew/homebrew-core"

    before do
      separator = Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR
      merge = [
        "merge", "base pull-request", "Alice", "alice@example.com", "Alice", "alice@example.com",
        "Merge pull request #123 from Homebrew/topic"
      ].join(separator)
      pull_request = [
        "pull-request", "base", "BrewTestBot", "test-bot@example.com", "BrewTestBot", "test-bot@example.com",
        "Change something"
      ].join(separator)
      git_log = [merge, pull_request, ""].join(Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR)
      allow(Utils).to receive(:safe_popen_read).and_return(git_log)
      allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation).and_return([])
    end

    it "counts a GitHub-authored PR once when Git only identifies its merger", :aggregate_failures do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 123, "repository_url" => "#{GitHub::API_URL}/repos/#{repository}" }])
      expect(scan_repository(command, repository, name: "Alice").fetch("alice").fetch(repository))
        .to eq(merged_pr_author: 1, merged_pr_merger: 1, merged_pr: 1, approved_pr_review: 0, coauthor: 0)
    end
  end

  context "with a merge and coauthored commits" do
    sig { returns(T::Hash[String, T::Hash[Symbol, Integer]]) }
    let(:counts) do
      command = described_class.new(["--user=alice"])
      separator = Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR
      record_separator = Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR
      merge = [
        "merge", "base pull-request", "Alice Example", "alice@example.com", "Alice Example", "alice@example.com",
        "Merge pull request #123 from Homebrew/topic"
      ].join(separator)
      pull_request = [
        "pull-request", "base", "Bob Example", "bob@example.com", "Bob Example", "bob@example.com",
        "Change something\n\nCo-authored-by: Alice Example <123+alice@users.noreply.github.com>"
      ].join(separator)
      coauthored = [
        "coauthored", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change another thing\n\nCo-authored-by: Bob Example <bob@example.com>"
      ].join(separator)

      command.parse_git_log(
        "#{merge}#{record_separator}#{pull_request}#{record_separator}#{coauthored}#{record_separator}",
        { "alice" => "Alice Example", "bob" => "bob" },
        github_identities: { "alice" => ["alice@example.com"], "bob" => ["bob", "Bob Example", "bob@example.com"] },
      )
    end

    it "attributes merged PRs once and learns non-Maintainer Git identities" do
      expect(counts).to eq(
        "alice" => {
          merged_pr_author: 0, merged_pr_merger: 1, merged_pr: 1, approved_pr_review: 0, coauthor: 1
        },
        "bob"   => {
          merged_pr_author: 1, merged_pr_merger: 0, merged_pr: 1, approved_pr_review: 0, coauthor: 1
        },
      )
    end
  end

  context "with amended commits" do
    sig { returns(T::Hash[String, T::Hash[Symbol, Integer]]) }
    let(:counts) do
      command = described_class.new(["--user=alice"])
      separator = Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR
      record_separator = Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR
      base = ["base", "", "Maintainer", "maintainer@example.com", "Maintainer", "maintainer@example.com", "Base"]
             .join(separator)
      amended = [
        "amended", "base", "Alice Example", "alice@example.com", "John", "bob@example.com", "Change something"
      ].join(separator)
      merge = [
        "merge", "base amended", "Alice Example", "alice@example.com", "Joe", "alice@example.com",
        "Merge pull request #123 from Homebrew/topic"
      ].join(separator)

      command.parse_git_log(
        "#{merge}#{record_separator}#{amended}#{record_separator}#{base}#{record_separator}",
        { "alice" => "Alice Example", "bob" => "Bob Example" },
        github_identities: { "alice" => ["alice@example.com"], "bob" => ["bob@example.com"] },
      )
    end

    it "attributes amended committers as coauthors" do
      expect(counts.fetch("bob").fetch(:coauthor)).to eq(1)
    end
  end

  context "for a username" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new(["--user=alice", "--repositories=Homebrew/homebrew-core"]) }

    sig { returns(String) }
    def repository = "Homebrew/homebrew-core"

    before do
      commit = [
        "commit", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change something\n\nCo-authored-by: Alice Example <a.example@example.com>"
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)
      allow(Utils).to receive(:safe_popen_read)
        .and_return("#{commit}#{Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR}")
      allow(GitHub::API).to receive(:open_rest).with(GitHub.url_to("users", "alice"))
                                               .and_return({ "name"  => "Alice Example",
                                                             "email" => "a.example@example.com" })
    end

    it "matches commits under a GitHub profile's name and email" do
      allow(GitHub).to receive_messages(search_issues: [], search_approved_pull_requests_in_user_or_organisation: [])

      results = scan_repository(command, repository)

      expect(results.fetch("alice").fetch(repository).fetch(:coauthor)).to eq(1)
    end
  end

  context "with a shared GitHub profile name" do
    sig { returns(T::Hash[String, T::Hash[Symbol, Integer]]) }
    let(:counts) do
      command = described_class.new(["--user=alice"])
      ambiguous = [
        "ambiguous", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change something\n\nCo-authored-by: Alex <unknown@example.com>"
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)
      by_email = [
        "by-email", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change another thing\n\nCo-authored-by: Alex <bob@example.com>"
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)

      command.parse_git_log(
        "#{ambiguous}#{Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR}#{by_email}#{Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR}",
        { "alice" => "alice", "bob" => "bob" },
        github_identities: { "alice" => %w[alice Alex alice@example.com], "bob" => %w[bob Alex bob@example.com] },
      )
    end

    it "skips the ambiguous name" do
      expect(counts.transform_values { |user_counts| user_counts.fetch(:coauthor) }).to eq("alice" => 0, "bob" => 1)
    end
  end

  context "with an exact email match" do
    sig { returns(T::Hash[String, T::Hash[Symbol, Integer]]) }
    let(:counts) do
      command = described_class.new(["--user=alice"])
      commit = [
        "commit", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change something\n\nCo-authored-by: Alex <bob@example.com>"
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)

      command.parse_git_log(
        "#{commit}#{Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR}",
        { "alice" => "alice", "bob" => "bob" },
        github_identities: { "alice" => %w[alice Alex alice@example.com], "bob" => %w[bob bob@example.com] },
      )
    end

    it "prefers it over a GitHub profile name" do
      expect(counts.transform_values { |user_counts| user_counts.fetch(:coauthor) }).to eq("alice" => 0, "bob" => 1)
    end
  end

  context "with GitHub no-reply usernames" do
    sig { returns(T::Hash[String, T::Hash[Symbol, Integer]]) }
    let(:counts) do
      command = described_class.new(["--user=alice"])
      unrelated = [
        "unrelated", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change something\n\nCo-authored-by: Other Alice <alice@unrelated.example.com>"
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)
      noreply = [
        "noreply", "base", "Someone Else", "someone@example.com", "Someone Else", "someone@example.com",
        "Change another thing\n\nCo-authored-by: A. Example <123+alice@users.noreply.github.com>"
      ].join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)

      command.parse_git_log(
        "#{unrelated}#{Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR}#{noreply}#{Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR}",
        { "alice" => "Alice Example" },
      )
    end

    it "matches them and ignores other emails' local parts" do
      expect(counts.fetch("alice").fetch(:coauthor)).to eq(1)
    end
  end

  context "with Git contributions meeting the Lead thresholds" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice"]) }

    sig { returns(T::Hash[Symbol, Integer]) }
    let(:counts) do
      {
        merged_pr_author: 0, merged_pr_merger: 0, merged_pr: 25, approved_pr_review: 0, coauthor: 0
      }
    end

    before do
      allow(Utils).to receive(:safe_popen_read).and_return("")
      allow(command).to receive(:parse_git_log).and_return("alice" => counts)
      allow(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2025-12-01..2026-02-28")
        .and_return([])
    end

    it "skips approval queries", :aggregate_failures do
      repositories = {
        "Homebrew/brew"          => [Pathname("/Homebrew/brew"), "origin/HEAD"],
        "Homebrew/homebrew-core" => [Pathname("/Homebrew/homebrew-core"), "origin/HEAD"],
      }
      expect(GitHub).not_to receive(:search_approved_pull_requests_in_user_or_organisation)
      expect(scan_primary_repositories(command, repositories)).to eq({
        "alice" => { "Homebrew/brew" => counts, "Homebrew/homebrew-core" => counts },
      })
    end
  end

  sig { params(repositories: T::Array[String]).void }
  def stub_approved_reviews(repositories)
    allow(GitHub).to receive(:search_issues)
      .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2025-12-01..2026-02-28")
      .and_return([])
    allow(GitHub).to receive(:search_approved_pull_requests_in_user_or_organisation)
      .with("Homebrew", "alice", from: "2025-12-01", to: "2026-02-28")
      .and_return(repositories.map { |repo| { "repository_url" => "#{GitHub::API_URL}/repos/Homebrew/#{repo}" } })
  end

  context "with a capped organisation-wide review search" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { described_class.new(["--user=alice"]) }

    before do
      allow(Utils).to receive(:safe_popen_read).and_return("brew", "core", "cask")
      allow(command).to receive(:parse_git_log) do |output, _|
        contributions = empty_contributions
        contributions[:coauthor] = 500 if output == "cask"
        { "alice" => contributions }
      end
      stub_approved_reviews(Array.new(100, "homebrew-cask"))
    end

    sig { returns(T::Hash[String, Integer]) }
    let(:approvals) do
      results = scan_primary_repositories(command, primary_repository_refs)
      results.fetch("alice").transform_values { |counts| counts.fetch(:approved_pr_review) }
    end

    it "scopes capped review searches by repository until Lead activity is known", :aggregate_failures do
      expect(GitHub).to receive(:search_issues)
        .with("", is: "pr", review: "approved", repo: "Homebrew/brew", reviewed_by: "alice",
              from: "2025-12-01", to: "2026-02-28")
        .and_return(Array.new(25) { {} })
      expect(approvals).to eq("Homebrew/brew" => 25, "Homebrew/homebrew-core" => 0, "Homebrew/homebrew-cask" => 100)
    end
  end

  context "with approved review searches" do
    sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
    let(:results) do
      command = described_class.new(["--user=alice"])
      repositories = primary_repository_refs
      allow(Utils).to receive(:safe_popen_read).and_return("")
      allow(command).to receive(:parse_git_log) { { "alice" => empty_contributions } }
      stub_approved_reviews(%w[brew homebrew-core])

      scan_primary_repositories(command, repositories)
    end

    it "excludes the end date" do
      expect(results.transform_values do |repository_counts|
        repository_counts.transform_values { |repository_count| repository_count.fetch(:approved_pr_review) }
      end).to eq("alice" => { "Homebrew/brew" => 1, "Homebrew/homebrew-core" => 1, "Homebrew/homebrew-cask" => 0 })
    end
  end

  context "when scanning maintainer activity" do
    # Keep each Sorbet signature with its let declaration.
    # rubocop:disable RSpec/ScatteredLet
    sig { returns(Homebrew::DevCmd::Contributions) }
    let(:command) { described_class.new(["--maintainer-report-csv=2026-1"]) }

    sig { returns(T::Array[String]) }
    let(:repositories) { %w[Homebrew/brew Homebrew/homebrew-core] }

    sig { returns(T::Hash[Symbol, Integer]) }
    let(:counts) { { merged_pr_merger: 25, approved_pr_review: 0, closed_issue: 0 } }
    # rubocop:enable RSpec/ScatteredLet

    before do
      allow(Utils).to receive(:safe_popen_read).and_return("")
      allow(command).to receive(:parse_git_log) { { "alice" => counts.dup } }
      allow(command).to receive_messages(github_identities_for_username: ["alice"], closed_issue_counts: {})
    end

    context "when another person authored the last commit" do
      before do
        allow(command).to receive(:parse_git_log).and_call_original
        output = [
          ["merge", "base tip", "Alice", "alice@example.com", "Alice", "alice@example.com",
           "Merge pull request #123 from Homebrew/topic"],
          ["tip", "base", "Bot", "bot@example.com", "Bot", "bot@example.com", "Change something"],
        ].map { |fields| fields.join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR) }
         .join(Homebrew::DevCmd::Contributions::GIT_LOG_RECORD_SEPARATOR)
        allow(Utils).to receive(:safe_popen_read).and_return(output)
        allow(GitHub::API).to receive(:open_graphql)
          .and_return({ "data" => { "repository" => { "pr123" => { "author" => { "login" => "alice" } } } } })
        allow(GitHub::API).to receive(:open_rest).with(an_instance_of(URI::HTTPS)) do |uri|
          if URI.decode_www_form(uri.query.to_s).to_h.fetch("q").include?("reviewed-by:")
            { "items" => [], "total_count" => 0 }
          else
            { "items" => [{ "number" => 123 }], "total_count" => 1 }
          end
        end
      end

      it "excludes self-merges even" do
        results = scan_repository(command, "Homebrew/brew", name: "Alice", skip_reviews: true)

        expect(results.fetch("alice").fetch("Homebrew/brew").fetch(:merged_pr_merger)).to eq(0)
      end
    end

    context "with an unavailable pull request" do
      sig { returns([T::Array[T::Array[T.nilable(Integer)]], Integer]) }
      let(:merge_counts) do
        calls = 0
        allow(GitHub::API).to receive(:open_graphql).with(anything, variables: anything, raise_errors: false) do
          calls += 1
          { "data"   => { "repository" => (1..100).to_h do |number|
            next ["pr1", nil] if number == 1

            first_batch = number <= 50
            ["pr#{number}", { "author" => { "login" => first_batch ? "ALICE" : "bob" } }]
          end },
            "errors" => [{ "type" => "NOT_FOUND", "path" => ["repository", "pr1"], "message" => "PR unavailable" }] }
        end
        allow(GitHub::API).to receive(:open_rest).and_raise("Unexpected API search")
        results = Array.new(2) do
          command.scan_maintainer_contributions(
            ["Homebrew/brew"], { "alice" => { "Homebrew/brew" => counts.dup } }, { "alice" => "alice" },
            { "alice" => { "Homebrew/brew" => (1..2000).to_set(&:to_s) } },
            from: "2026-01-01", to: "2026-02-01", skip_reviews_if_lead_met: true, progress: false
          ).fetch("alice").fetch("Homebrew/brew").values_at(:merged_pr_merger, :merges_skipped)
        end
        [results, calls]
      end

      it "caches missing PRs and stops after verifying enough non-self merges" do
        expect(merge_counts).to eq([[[50, 1], [50, 1]], 1])
      end
    end

    sig { params(numbers: T::Set[String]).void }
    def scan_merged_pull_requests(numbers)
      command.scan_maintainer_contributions(
        ["Homebrew/brew"], { "alice" => { "Homebrew/brew" => counts.dup } }, { "alice" => "alice" },
        { "alice" => { "Homebrew/brew" => numbers } },
        from: "2026-01-01", to: "2026-02-01", skip_reviews_if_lead_met: true, progress: false
      )
    end

    sig { params(repos: T::Array[String], refs: T::Hash[String, [Pathname, String]]).void }
    def scan_activity(repos, refs = {})
      command.scan_contributions(
        "Homebrew", repos, refs, { "alice" => "Alice" }, from: "2026-01-01", to: "2026-02-01",
        skip_reviews_if_lead_met: true, progress: false
      )
    end

    it "does not assess inactivity when an unavailable PR could change the result" do
      allow(GitHub::API).to receive_messages(open_graphql: { "data" => {
        "repository" => (1..40).to_h do |number|
          next ["pr1", nil] if number == 1

          ["pr#{number}", { "author" => { "login" => "bob" } }]
        end,
      } }, open_rest: { "items" => [], "total_count" => 0 })
      expect { scan_merged_pull_requests((1..40).to_set(&:to_s)) }
        .to raise_error(SystemExit).and output(/unavailable PRs could change the activity assessment/).to_stderr
    end

    it "propagates API errors unrelated to individual missing PRs" do
      allow(GitHub::API).to receive(:open_graphql).and_return({
        "data"   => { "repository" => nil },
        "errors" => [{ "type" => "NOT_FOUND", "path" => ["repository"], "message" => "Repository unavailable" }],
      })
      expect { scan_merged_pull_requests(Set["123"]) }
        .to raise_error(GitHub::API::Error, "Repository unavailable")
    end

    it "skips review queries when merges already meet both repository thresholds" do
      expect(command).not_to receive(:approved_pull_request?)
      refs = repositories.to_h { |repo| [repo, [Pathname("/#{repo}"), "origin/HEAD"]] }
      scan_activity(repositories, refs)
    end

    context "with enough confirmed contributions" do
      sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
      let(:results) do
        counts[:merged_pr_merger] = 19
        allow(GitHub::API).to receive(:open_rest).with(an_instance_of(URI::HTTPS)).and_return(
          { "items" => [{ "number" => 123 }, { "number" => 124 }, { "number" => 125 }], "total_count" => 3 },
        )
        allow(command).to receive(:approved_pull_request?).and_return(true)

        command.scan_contributions(
          "Homebrew",
          repositories, repositories.to_h { |repo| [repo, [Pathname("/#{repo}"), "origin/HEAD"]] },
          { "alice" => "Alice" }, from: "2026-01-01", to: "2026-02-01",
          skip_reviews_if_lead_met: true, progress: false
        )
      end

      it "stops verifying approvals" do
        expect(results.fetch("alice").transform_values { |result| result.fetch(:approved_pr_review) })
          .to eq("Homebrew/brew" => 2, "Homebrew/homebrew-core" => 1)
      end
    end

    context "when earlier matches are not approvals" do
      sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
      let(:results) do
        allow(GitHub::API).to receive(:open_rest).with(an_instance_of(URI::HTTPS)) do |uri|
          { "items" => [{ "number" => uri.query.include?("page=2") ? 124 : 123 }], "total_count" => 101 }
        end
        allow(command).to receive(:approved_pull_request?) { |_, number, *_args| number == 124 }

        command.scan_maintainer_contributions(
          ["Homebrew/brew"],
          { "alice" => { "Homebrew/brew" => { merged_pr_merger: 0, approved_pr_review: 0, closed_issue: 0 } } },
          { "alice" => "alice" }, { "alice" => { "Homebrew/brew" => Set.new } },
          from: "2026-01-01", to: "2026-02-01", skip_reviews_if_lead_met: false, progress: false
        )
      end

      it "continues onto later candidate pages" do
        expect(results.fetch("alice").fetch("Homebrew/brew").fetch(:approved_pr_review)).to eq(1)
      end
    end

    context "when the same maintainer merged the PR" do
      before do
        allow(GitHub::API).to receive(:open_graphql)
          .and_return({ "data" => { "repository" => { "pr123" => { "author" => { "login" => "bob" } } } } })
        allow(command).to receive(:parse_git_log) do |_, _, merger_pull_requests:, **_kwargs|
          merger_pull_requests.fetch("alice") << "123"
          { "alice" => counts.dup }
        end
        allow(GitHub::API).to receive(:open_rest).with(an_instance_of(URI::HTTPS)) do |uri|
          if URI.decode_www_form(uri.query.to_s).to_h.fetch("q").include?("reviewed-by:")
            { "items" => [{ "number" => 123 }], "total_count" => 1 }
          else
            { "items" => [], "total_count" => 0 }
          end
        end
      end

      it "does not count a review again" do
        expect(command).not_to receive(:approved_pull_request?)

        scan_repository(command, "Homebrew/brew", name: "Alice")
      end
    end

    it "rejects incomplete candidate searches before reporting inactivity" do
      allow(GitHub::API).to receive(:open_rest).with(an_instance_of(URI::HTTPS)).and_return(
        { "items" => [], "total_count" => 0, "incomplete_results" => true },
      )
      expect { scan_activity(["Homebrew/brew"]) }.to raise_error(SystemExit)
    end

    it "counts issue closures towards the activity thresholds" do
      allow(command).to receive(:closed_issue_counts).and_return("alice" => 25)
      expect(command).not_to receive(:approved_pull_request?)
      scan_activity(repositories)
    end
  end

  sig { returns(Homebrew::DevCmd::Contributions) }
  def report_command = described_class.new(["--maintainer-report-csv=2026-1"])

  context "for an identical completed-period maintainer scan" do
    before do
      output = ["merge", "base tip", "Alice", "alice@example.com", "Alice", "alice@example.com",
                "Merge pull request #123 from bob/topic"]
               .join(Homebrew::DevCmd::Contributions::GIT_LOG_FIELD_SEPARATOR)
      allow(Utils).to receive(:safe_popen_read).and_return(output)
      allow(GitHub::API).to receive_messages(
        open_rest:    { "items" => [{ "number" => 456 }], "total_count" => 1 },
        open_graphql: { "data" => { "repository" => { "pr123" => { "author" => { "login" => "bob" } } } } },
      )
      issues = { "issues" => { "nodes" => [], "pageInfo" => { "hasNextPage" => false } } }
      pull_request = { "pullRequest" => {
        "mergedAt" => "2026-01-20T00:00:00Z", "author" => { "login" => "bob" },
        "timelineItems" => {
          "nodes"    => [{ "id" => "review", "author" => { "login" => "alice" },
                        "submittedAt" => "2026-01-15T12:00:00Z", "state" => "APPROVED",
                        "authorCanPushToRepository" => true }],
          "pageInfo" => { "hasNextPage" => false },
        }
      } }
      allow(GitHub::API).to receive(:paginate_graphql) do |query, **_kwargs, &block|
        block.call("repository" => (query.include?("issues(") ? issues : pull_request))
      end
    end

    sig { returns(T::Hash[String, T::Hash[String, T::Hash[Symbol, Integer]]]) }
    let(:cached_scan) do
      scan = -> { scan_repository(report_command, "Homebrew/brew", name: "Alice", skip_reviews: true) }
      scan.call
      [:open_rest, :open_graphql, :paginate_graphql].each do |method|
        allow(GitHub::API).to receive(method).and_raise("Unexpected API call on a cached rerun")
      end
      scan.call
    end

    it "reuses all API responses" do
      expect(cached_scan.dig("alice",
                             "Homebrew/brew")).to eq(merged_pr_merger: 1, approved_pr_review: 1, closed_issue: 0)
    end
  end

  context "with historical reports using the old contribution criteria" do
    sig { returns(T.nilable(T::Hash[String, [T::Boolean, T::Boolean]])) }
    let(:result) do
      command = described_class.new([])
      Dir.chdir(mktmpdir) do
        Pathname("brew-contributions-2026-01-01-to-2026-02-01.csv")
          .write("username,brew issues closed,brew total,core total,cask total\nAlice,0,50,50,0\n")
        command.maintainer_activity_report("2026-01-01", "2026-02-01")
      end
    end

    it "rejects the reports" do
      expect(result).to be_nil
    end
  end

  context "with a completed GitHub request" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    subject(:command) { report_command }

    sig { returns(T::Array[String]) }
    def key = %w[approved Homebrew alice 2026-1]

    sig { returns(T::Array[T::Hash[String, String]]) }
    def results = [{ "repository_url" => "#{GitHub::API_URL}/repos/Homebrew/brew" }]

    sig { returns(Pathname) }
    let(:cache_file) do
      command.cached_github_request(Array, *key, to: "2026-03-01") { results }
      HOMEBREW_CACHE.children.fetch(0)
    end

    it "serves the second request from the cache", :aggregate_failures do
      expect(command.cached_github_request(Array, *key, to: "2026-03-01") { results }).to eq(results)
      expect(command.cached_github_request(Array, *key, to: "2026-03-01") { raise "Cache miss" }).to eq(results)
    end

    it "names the cache file using the request digest" do
      expect(cache_file.basename.to_s).to match(/\Acontributions--[a-f\d]{64}\.json\z/)
    end

    it "writes a cache file that brew cleanup can remove", :aggregate_failures do
      expect do
        Homebrew::Cleanup.new(days: 0, cache: HOMEBREW_CACHE)
                         .cleanup_cache([{ path: cache_file, type: nil }], cleanup_unreferenced: false)
      end.to output(/Removing:/).to_stdout
      expect(cache_file).not_to exist
    end
  end

  context "with a secondary rate limit" do
    sig { returns(GitHub::API::RateLimitExceededError) }
    subject(:error) do
      GitHub::API::RateLimitExceededError.new("Secondary rate limit", reset: 0, resource: "secondary", limit: 0)
    end

    sig { returns(T::Array[Integer]) }
    let(:delays) { [] }

    before do
      allow(GitHub::API).to receive(:sleep_for_rate_limit) do |_, minimum:|
        delays << minimum
        raise "Too many retries" if delays.length > 3
      end
    end

    it "backs off secondary limits and stops after three retries", :aggregate_failures do
      api = instance_double(Proc)
      expect(api).to receive(:call).exactly(4).times.and_raise(error)
      expect { described_class.new([]).cached_github_request(Array, "limited", to: "2026-03-01", &api.method(:call)) }
        .to raise_error(error)
      expect(delays).to eq([60, 120, 240])
    end
  end

  it "warns about unreadable cache files before deleting them" do
    command = described_class.new(["--maintainer-report-csv=2026-1"])
    command.cached_github_request(Array, "approved", to: "2026-03-01") { [] }
    HOMEBREW_CACHE.children.fetch(0).write("not json")

    expect { command.cached_github_request(Array, "approved", to: "2026-03-01") { [] } }
      .to output(/Deleting unreadable contributions cache/).to_stderr
  end

  it "warns about cached results of an unexpected type before deleting them" do
    command = described_class.new(["--maintainer-report-csv=2026-1"])
    command.cached_github_request(Hash, "user-profile", to: "2026-03-01") { {} }

    expect do
      command.cached_github_request(Array, "user-profile", to: "2026-03-01") { [] }
    end.to output(/Deleting contributions cache .* containing Hash rather than Array/).to_stderr
  end

  context "with GitHub profile lookups" do
    sig { returns(Homebrew::DevCmd::Contributions) }
    let!(:command) { described_class.new(["--user=alice"]) }

    it "caches the results", :aggregate_failures do
      expect(GitHub::API).to receive(:open_rest).with(GitHub.url_to("users", "alice"))
                                                .once
                                                .and_return({ "name"  => "Alice Example",
                                                              "email" => "alice@example.com" })

      identities = Array.new(2) { command.github_identities_for_username("alice", to: "2026-03-01") }

      expect(identities).to eq([["alice", "Alice Example", "alice@example.com"]] * 2)
    end
  end

  it "retains former usernames as Git identities in maintainer reports" do
    command = described_class.new(["--maintainer-report-csv=2026-1"])

    expect(command.github_identities_for_username("branchv", to: "2026-03-01"))
      .to eq(["branchv", "branchvincent"])
  end

  it "resolves requested former usernames only in maintainer mode" do
    expect([[], ["--maintainer-report-csv=2026-1"]].map do |arguments|
      described_class.new(arguments).github_username_for("branchvincent", to: "2026-03-01")
    end).to eq(["branchvincent", "branchv"])
  end

  it "returns only the username for a missing GitHub profile" do
    command = described_class.new(["--user=alice"])
    allow(GitHub::API).to receive(:open_rest).and_raise(GitHub::API::HTTPNotFoundError, "Not Found")

    expect(command.github_identities_for_username("alice", to: "2026-03-01")).to eq(["alice"])
  end

  it "uses both explicit date bounds for a contribution report" do
    cmd = described_class.new(["--from=2025-01-02", "--to=2025-04-05"])
    expect(cmd.report_dates).to eq(["2025-01-02", "2025-04-05"])
  end

  it "reports a zero total when a user has no contributions" do
    cmd = described_class.new([])
    expect { cmd.print_contributions("example", {}, from: "2025-01-01", to: "2025-03-01") }
      .to output(/example contributed 0 times/).to_stdout
  end

  it "marks counts that reached a search cap as lower bounds" do
    cmd = described_class.new([])
    expect { cmd.print_contributions("example", { approved_pr_review: 100 }, from: "2025-01-01", to: "2025-03-01") }
      .to output(<<~EOS).to_stdout
        example contributed >=100 times (approved-review search matches) and >=100 times (total) between 2025-01-01 and 2025-03-01.
      EOS
  end

  describe "#report_dates" do
    test_each_hash({
      "--maintainer-report-csv=2026-5"            => "requires YEAR-QUARTER or both `--from` and `--to`.",
      "--maintainer-report-csv --from=2026-01-01" => "requires both `--from` and `--to`.",
      "--maintainer-report-csv=2026-1 --from=2026-01-01 --to=2026-02-01" =>
                                                     "Use `--maintainer-report-csv` without a value with `--from` " \
                                                     "and `--to`.",
    }) do |arguments, message|
      it "rejects #{arguments}" do
        expect { described_class.new(arguments.split).report_dates }
          .to raise_error(SystemExit).and output(a_string_ending_with("#{message}\n")).to_stderr
      end
    end
  end

  describe "#github_username_for" do
    it "skips GitHub searches for an email without a unique public account", :aggregate_failures do
      allow(GitHub).to receive(:search).with("users", '"alice@example.com" in:email')
                                       .and_return({ "items" => [{ "login" => "alice" }, { "login" => "alice2" }] })

      expect { expect(described_class.new([]).github_username_for("alice@example.com", to: "2026-03-01")).to be_nil }
        .to output(/Could not find a unique public GitHub account for alice@example\.com; skipping/).to_stderr
    end

    it "skips GitHub searches when GitHub rejects the email search", :aggregate_failures do
      allow(GitHub).to receive(:search).and_raise(GitHub::API::ValidationFailedError.new("Validation Failed", []))

      expect { expect(described_class.new([]).github_username_for("alice@example.com", to: "2026-03-01")).to be_nil }
        .to output(/Could not search for a public GitHub account for alice@example\.com; skipping/).to_stderr
    end
  end

  it "asks for a shorter reporting period when an issue has more closures than one page" do
    allow(GitHub::API).to receive(:paginate_graphql) do |*_args, &block|
      block.call("repository" => { "issues" => {
        "nodes"    => [{ "createdAt"     => "2026-01-01T00:00:00Z",
                         "timelineItems" => { "nodes" => [], "pageInfo" => { "hasNextPage" => true } } }],
        "pageInfo" => { "hasNextPage" => false },
      } })
    end

    expect { described_class.new([]).closed_issue_counts("Homebrew/brew", from: "2026-01-01", to: "2026-02-01") }
      .to raise_error(SystemExit)
      .and output(%r{Too many issue closures in Homebrew/brew; use a shorter reporting period\.}).to_stderr
  end

  it "warns that Lead Maintainer promotion data is incomplete without an older report", :aggregate_failures do
    command = described_class.new(["--maintainer-report-csv=2026-1"])

    expect do
      reports = Dir.chdir(mktmpdir) do
        Pathname("brew-contributions-2025-09-01-to-2025-12-01.csv")
          .write("username,brew first approvals,brew total,core total,cask total\nAlice,0,25,25,0\n")
        command.previous_maintainer_reports("2025-12-01")
      end
      expect(reports).to eq([{ "alice" => [true, true] }])
    end.to output(<<~EOS).to_stderr
      Warning: Could not find brew-contributions-2025-06-01-to-2025-09-01.csv; Lead Maintainer promotion data is incomplete.
    EOS
  end

  describe "#run" do
    sig { returns(T::Array[String]) }
    def january = ["--from=2026-01-01", "--to=2026-02-01"]

    # Answers every GitHub search, local Git history lookup and Git command with no activity
    # and keeps the command from cloning the primary taps.
    sig { void }
    def stub_no_contributions
      allow(GitHub).to receive_messages(search_issues: [], search_approved_pull_requests_in_user_or_organisation: [])
      allow(Utils).to receive(:safe_popen_read).and_return("")
      allow(SystemCommand).to receive(:run).and_return(instance_double(SystemCommand::Result))
      [CoreTap.instance, CoreCaskTap.instance].each { |tap| allow(tap).to receive(:install) }
    end

    it "requires a maintainer report for Maintainer exemptions" do
      expect { described_class.new(["--maintainer-exempt=alice"]).run }
        .to raise_error(SystemExit)
        .and output(/`--maintainer-exempt` requires `--maintainer-report-csv`\./).to_stderr
    end

    it "rejects a team without an organisation" do
      expect { described_class.new(["--team=team"]).run }
        .to raise_error(SystemExit).and output(%r{Team must be in the format `organisation/team`!}).to_stderr
    end

    it "rejects repositories from different organisations" do
      expect { described_class.new(["--user=alice", "--repositories=Homebrew/brew,example/project"]).run }
        .to raise_error(SystemExit)
        .and output(/All repositories must be under the same user or organisation!/).to_stderr
    end

    it "reports on a team's members across the source repositories of its organisation", :aggregate_failures do
      stub_no_contributions
      allow(GitHub).to receive(:members_by_team).with("example", "team").and_return({ "alice" => "Alice" })
      expect(GitHub).to receive(:organisation_repositories).with("example", "2026-01-01", "2026-02-01", true)
                                                           .and_return(["example/project"])

      expect { described_class.new(["--team=example/team", "--verbose", *january]).run }
        .to output(<<~EOS).to_stdout
          Date range is between 2026-01-01 and 2026-02-01.
          Getting members for example/team...
          Getting repositories for example...
          alice contributed 0 times (total) between 2026-01-01 and 2026-02-01.
        EOS
    end

    it "counts merged PRs in each of several requested repositories" do
      stub_no_contributions
      allow(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "example", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return(%w[one two other].each_with_index.map do |repository, number|
          { "number" => number, "repository_url" => "#{GitHub::API_URL}/repos/example/#{repository}" }
        end)

      expect { described_class.new(["--user=alice", "--repositories=example/one,example/two", *january]).run }
        .to output(/alice contributed 2 times \(merged PRs authored\), 2 times \(qualifying merged PRs\)/).to_stdout
    end

    it "treats `primary` as Homebrew's primary repositories" do
      stub_no_contributions
      allow(GitHub).to receive(:search_issues)
        .with("", is: "merged", user: "Homebrew", author: "alice", merged: "2026-01-01..2026-01-31")
        .and_return([{ "number" => 1, "repository_url" => "#{GitHub::API_URL}/repos/Homebrew/homebrew-cask" }])

      expect { described_class.new(["--user=alice", "--repositories=primary", *january]).run }
        .to output(/alice contributed 1 time \(merged PRs authored\)/).to_stdout
    end

    context "without users or repositories" do
      sig { returns(Homebrew::DevCmd::Contributions) }
      subject(:command) { described_class.new(["--verbose", *january]) }

      before do
        stub_no_contributions
        allow(GitHub).to receive(:members_by_team).with("Homebrew", "maintainers").and_return({ "alice" => "Alice" })
      end

      it "reports on Homebrew's maintainers" do
        expect { command.run }.to output(<<~EOS).to_stdout
          Date range is between 2026-01-01 and 2026-02-01.
          Getting members for Homebrew/maintainers...
          alice contributed 0 times (total) between 2026-01-01 and 2026-02-01.
        EOS
      end

      it "fetches the latest commits of primary repositories that are available locally", :aggregate_failures do
        fetch_args = ["-C", HOMEBREW_REPOSITORY, "fetch", "--quiet", "--force", "origin",
                      "+refs/heads/*:refs/remotes/origin/*"]
        expect(SystemCommand).to receive(:run).with(Utils::Git.git, hash_including(args: fetch_args))
                                              .and_return(instance_double(SystemCommand::Result))

        expect { command.run }
          .to output(%r{Fetching latest commits for Homebrew/brew\.\.\.}).to_stderr.and output.to_stdout
      end

      it "taps primary repositories that are missing", :aggregate_failures do
        expect(CoreCaskTap.instance).to receive(:install).with(force: true)

        expect { command.run }
          .to output(%r{Repository Homebrew/homebrew-cask not yet tapped\. Tapping it now\.\.\.}).to_stderr
          .and output.to_stdout
      end
    end

    it "requires local Git repositories for a maintainer report" do
      stub_no_contributions
      allow(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["contributions"])

      expect { described_class.new(["--maintainer-report-csv=2026-1"]).run }
        .to raise_error(SystemExit)
        .and output(%r{Could not find a local Git repository for Homebrew/homebrew-cask\.}).to_stderr
    end
  end
end
