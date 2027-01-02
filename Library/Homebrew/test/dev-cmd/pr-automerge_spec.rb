# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/pr-automerge"

RSpec.describe Homebrew::DevCmd::PrAutomerge do
  it_behaves_like "parseable arguments"

  describe "#run" do
    sig { params(number: Integer, title: String, repository: String).returns(T::Hash[String, T.any(Integer, String)]) }
    def pull_request(number, title, repository: "Homebrew/homebrew-core")
      { "number" => number, "title" => title, "html_url" => "https://github.com/#{repository}/pull/#{number}" }
    end

    it "searches for approved, passing pull requests without the default excluded labels", :aggregate_failures do
      expect(GitHub).to receive(:search_issues).with(
        "is:pr is:open repo:Homebrew/homebrew-core draft:false status:success review:approved " \
        '-label:"do not merge" -label:"new formula" -label:"automerge-skip" -label:"pre-release" ' \
        '-label:"CI-published-bottle-commits"',
      ).and_return([])

      expect { described_class.new([]).run }.to output("==> No matching pull requests\n").to_stdout
    end

    it "builds the search query from the tap, status, approval and label options" do
      expect(GitHub).to receive(:search_issues).with(
        "is:pr is:open repo:Homebrew/homebrew-foo draft:false -status:pending " \
        'label:"ready" -label:"wip" -label:"blocked"',
      ).and_return([])

      described_class.new(
        %w[--tap=homebrew/foo --ignore-failures --without-approval --with-label=ready --without-labels=wip,blocked],
      ).run
    end

    it "lists the matching pull requests with the command that publishes them" do
      allow(GitHub).to receive(:search_issues).and_return([pull_request(1, "foo 1.0"), pull_request(2, "bar 2.0")])

      expect { described_class.new([]).run }.to output(<<~EOS).to_stdout
        ==> 2 matching pull requests:
        #1: foo 1.0
        #2: bar 2.0
        ==> Now run:
          brew pr-publish --tap=homebrew/core \\
            https://github.com/Homebrew/homebrew-core/pull/1 \\
            https://github.com/Homebrew/homebrew-core/pull/2
      EOS
    end

    it "publishes the matching pull requests of another tap with --publish", :aggregate_failures do
      allow(GitHub).to receive(:search_issues)
        .and_return([pull_request(3, "baz 3.0", repository: "Homebrew/homebrew-foo")])
      expect(Utils::BrewCommand).to receive(:run!).with(
        "pr-publish", "--tap=homebrew/foo", "--workflow=publish.yml", "--autosquash",
        "https://github.com/Homebrew/homebrew-foo/pull/3"
      )

      expect { described_class.new(%w[--publish --tap=homebrew/foo --workflow=publish.yml --autosquash]).run }
        .to output("==> 1 matching pull request:\nHomebrew/homebrew-foo#3: baz 3.0\n").to_stdout
    end
  end
end
