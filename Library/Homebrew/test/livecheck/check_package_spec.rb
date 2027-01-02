# typed: strict
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck do
  sig { returns(Homebrew::Livecheck::Progress) }
  def progress = Homebrew::Livecheck::Progress.new(total: 1, enabled: false)

  sig { params(stable_version: String).returns(Formula) }
  def test_formula(stable_version = "0.0.1")
    formula("test") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/test-#{stable_version}.tgz"

      livecheck do
        url "https://brew.sh/test/"
        regex(/test[._-]v?(\d+(?:\.\d+)+(?:-release)?)\.t/i)
      end

      resource "foo" do
        url "https://brew.sh/foo-1.0.tar.gz"
        sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

        livecheck do
          url "https://brew.sh/foo/"
          regex(/foo[._-]v?(\d+(?:\.\d+)+)\.t/i)
        end
      end
    end
  end

  # Stands in for fetching the pages named in the `livecheck` blocks.
  sig { params(test_page: T::Hash[Symbol, T.anything]).void }
  def stub_pages(test_page)
    pages = { "https://brew.sh/test/" => test_page, "https://brew.sh/foo/" => { content: "foo-1.1.tar.gz" } }
    allow(Homebrew::Livecheck::Strategy).to receive(:page_content) { |url, **| pages.fetch(url) }
  end

  describe "::check_package" do
    it "returns the reason for skipping a formula as JSON" do
      f = formula("test") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-0.0.1.tgz"
        livecheck { skip "Not maintained" }
      end

      expect(described_class.check_package(f, progress:, json: true))
        .to include(formula: "test", status: "skipped", messages: ["Not maintained"])
    end

    it "prints the current and latest versions of a formula and its resources", :aggregate_failures do
      stub_pages({ content: "test-0.0.2.tgz" })

      expect { expect(described_class.check_package(test_formula, progress:, check_resources: true)).to be(true) }
        .to output("test: 0.0.1 ==> 0.0.2\n  foo: 1.0 ==> 1.1\n").to_stdout
    end

    it "highlights a current version that is newer than upstream" do
      ENV["HOMEBREW_COLOR"] = "1"
      stub_pages({ content: "test-0.0.2.tgz" })

      expect { described_class.check_package(test_formula("0.0.3"), progress:) }
        .to output("#{Tty.blue}test#{Tty.reset}: #{Tty.red}0.0.3#{Tty.reset} ==> 0.0.2\n").to_stdout
    end

    it "ignores a `-release` suffix on the latest version" do
      stub_pages({ content: "test-0.0.2-release.tgz" })

      expect(described_class.check_package(test_formula, progress:, json: true)).to eq({
        formula: "test",
        version: { current: "0.0.1", latest: "0.0.2", outdated: true, newer_than_upstream: false },
      })
    end

    it "compares the installed and latest commits of a HEAD-only formula" do
      f = formula("test-head-only") do
        T.bind(self, T.class_of(Formula))
        head "https://github.com/Homebrew/brew.git", branch: "main"
      end
      write_test_file(f.rack/"HEAD-abc1234"/AbstractTab::FILENAME, "{}")
      allow(f.head&.downloader).to receive(:fetch_last_commit).and_return("def5678")

      expect(described_class.check_package(f, progress:, json: true)).to eq({
        formula: "test-head-only",
        version: { current: "abc1234", latest: "def5678", outdated: true },
      })
    end

    context "when no versions are found" do
      before { stub_pages({ content: "No downloads" }) }

      it "reports an error and still prints the resource versions", :aggregate_failures do
        expect { expect(described_class.check_package(test_formula, progress:, check_resources: true)).to be_nil }
          .to output("  foo: 1.0 ==> 1.1\n").to_stdout.and output("Error: test: Unable to get versions\n").to_stderr
        expect(Homebrew).to be_failed
      end

      it "returns an error with the resource versions as JSON" do
        expect(described_class.check_package(test_formula, progress:, check_resources: true, json: true)).to include(
          formula:   "test",
          status:    "error",
          messages:  ["Unable to get versions"],
          resources: [include(resource: "foo", version: include(current: "1.0", latest: "1.1"))],
        )
      end
    end

    it "returns the error of the strategy as JSON" do
      stub_pages({ messages: ["Unable to fetch the page"] })

      expect(described_class.check_package(test_formula, progress:, json: true))
        .to include(formula: "test", status: "error", messages: ["Unable to fetch the page"])
    end
  end
end
