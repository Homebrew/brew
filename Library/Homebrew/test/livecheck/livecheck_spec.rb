# typed: true
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck do
  sig { returns(T.class_of(Homebrew::Livecheck)) }
  subject(:livecheck) { described_class }

  def cask_url = "https://brew.sh/test-0.0.1.dmg"
  def head_url = "https://github.com/Homebrew/brew.git"
  def homepage_url = "https://brew.sh"
  def livecheck_url = "https://formulae.brew.sh/api/formula/ruby.json"
  def stable_url = "https://brew.sh/test-0.0.1.tgz"
  def resource_url = "https://brew.sh/foo-1.0.tar.gz"
  let(:f) do
    formula("test") do
      T.bind(self, T.class_of(Formula))
      desc "Test formula"
      homepage "https://brew.sh"
      url "https://brew.sh/test-0.0.1.tgz"
      head "https://github.com/Homebrew/brew.git", branch: "main"

      livecheck do
        url "https://formulae.brew.sh/api/formula/ruby.json"
        regex(/"stable":"\d+(?:\.\d+)+"/i)
      end

      resource "foo" do
        url "https://brew.sh/foo-1.0.tar.gz"
        sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

        livecheck do
          url "https://brew.sh/test/releases"
          regex(/foo[._-]v?\d+(?:\.\d+)+\.t/i)
        end
      end
    end
  end
  let(:c) do
    Cask::CaskLoader.from_content(+<<-RUBY)
      cask "test" do
        version "0.0.1,2"

        url "https://brew.sh/test-0.0.1.dmg"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"

        livecheck do
          url "https://formulae.brew.sh/api/formula/ruby.json"
          regex(/"stable":"(\d+(?:.\d+)+)"/i)
        end
      end
    RUBY
  end

  def build_f_stable_url_only
    stable_url_s = stable_url

    formula("test_stable_url_only") do
      T.bind(self, T.class_of(Formula))
      desc "Test formula with only a stable URL"
      url stable_url_s
    end
  end

  def build_c_no_checkable_urls
    Cask::CaskLoader.from_content(+<<-RUBY)
      cask "test_no_checkable_urls" do
        version "1.2.3"

        name "Test"
        desc "Test cask with no checkable URLs"
      end
    RUBY
  end

  it "omits packages without a current version from quiet JSON results" do
    allow(described_class).to receive(:current_version).with(f).and_return(nil)
    progress = Homebrew::Livecheck::Progress.new(total: 1, enabled: false)

    expect(described_class.check_package(f, progress:, json: true, quiet: true)).to be_nil
  end

  it "omits resource metadata from non-verbose JSON results" do
    allow(livecheck).to receive(:resource_version).and_return({ resource: "foo", meta: { cached: true } })

    expect(livecheck.resource_versions(f, "0.0.2", json: true)).to eq([{ resource: "foo" }])
  end

  it "returns a resource error when no version matched" do
    allow(livecheck).to receive(:resource_version).and_return({})

    expect(livecheck.resource_versions(f, "0.0.2", json: true))
      .to contain_exactly(include(resource: "foo", status: "error", messages: ["Unable to get versions"]))
  end

  it "allows an explicit page match strategy even if not selected by URL" do
    strategy = Homebrew::Livecheck::Strategy::PageMatch

    expect(livecheck.strategy_applicable?(strategy, [], :page_match, url_spec: :stable)).to be(true)
  end

  describe "::livecheck_strategy_names" do
    context "when provided with a strategy class" do
      it "returns demodulized class name", :aggregate_failures do
        # We run this twice with the same argument to exercise the caching logic
        expect(livecheck.livecheck_strategy_names(Homebrew::Livecheck::Strategy::PageMatch)).to eq("PageMatch")
        expect(livecheck.livecheck_strategy_names(Homebrew::Livecheck::Strategy::PageMatch)).to eq("PageMatch")
      end
    end
  end

  it "includes the selected strategy and all applicable strategies in JSON metadata" do
    strategy = Homebrew::Livecheck::Strategy::PageMatch
    metadata = livecheck.strategy_metadata({ cached: true }, strategy_name: "PageMatch", strategies: [strategy],
                                           original_url: stable_url, url: stable_url)

    expect(metadata).to include(strategy: "PageMatch", strategies: ["PageMatch"], cached: true)
  end

  describe "::livecheck_find_versions_parameters" do
    context "when provided with a strategy class" do
      let(:strategy_class) do
        Class.new do
          extend Homebrew::Livecheck::Strategic

          def self.match?(_url) = true
          def self.find_versions(url:, regex: nil) = {}
        end
      end

      it "rejects a strategy requiring an explicit URL when none is configured" do
        stub_const("CustomStrategy", strategy_class)

        expect(livecheck.strategy_applicable?(strategy_class, [strategy_class], :custom, url_spec: nil)).to be(false)
      end

      it "returns parameter names", :aggregate_failures do
        parameters = strategy_class.method(:find_versions).parameters.map(&:second)

        # We run this twice with the same argument to exercise the caching logic
        expect(livecheck.livecheck_find_versions_parameters(strategy_class)).to eq(parameters)
        expect(livecheck.livecheck_find_versions_parameters(strategy_class)).to eq(parameters)
      end
    end
  end

  describe "::resolve_livecheck_reference" do
    context "when a third-party formula references a core formula" do
      let(:cross_gcc) do
        formula("cross-gcc", tap: Tap.fetch("user/tools"), url: stable_url) do
          T.bind(self, T.class_of(Formula))
          livecheck { formula "gcc" }
        end
      end

      before do
        source = write_test_file(mktmpdir/"gcc.rb", <<~RUBY)
          class Gcc < Formula
            url "#{stable_url}"
            livecheck { url "#{livecheck_url}" }
          end
        RUBY
        (Homebrew::API::HOMEBREW_CACHE_API_SOURCE/"Homebrew/homebrew-core/abc123/Formula/g/gcc.rb")
          .make_relative_symlink(source)
        api = Hash.new { {} }
        api["formula_tap_git_head"] = "abc123"
        api["formulae"] = {
          "gcc" => { "desc" => "GCC", "homepage" => homepage_url, "license" => "GPL-3.0-or-later",
                     "stable_version" => "0.0.1", "stable_url_args" => [stable_url],
                     "ruby_source_checksum" => source.sha256 },
        }
        allow(Homebrew::API::Internal).to receive(:fetch_packages_api!).and_return([api, false])
      end

      it "uses the livecheck block from source when homebrew/core is not tapped" do
        allow(CoreTap.instance).to receive(:installed?).and_return(false)

        expect(livecheck.resolve_livecheck_reference(cross_gcc)&.first)
          .to have_attributes(livecheck: have_attributes(url: livecheck_url))
      end

      it "resolves the reference when bump temporarily disables the API" do
        allow(CoreTap.instance).to receive(:installed?).and_return(false)

        Homebrew::API.with_no_api_env do
          expect(livecheck.resolve_livecheck_reference(cross_gcc)&.first)
            .to have_attributes(livecheck: have_attributes(url: livecheck_url))
        end
      end

      it "respects an explicit API opt-out", :no_api do
        allow(CoreTap.instance).to receive(:installed?).and_return(false)

        expect { livecheck.resolve_livecheck_reference(cross_gcc) }.to raise_error(FormulaUnavailableError)
      end

      it "refuses an untrusted homebrew/core checkout", :trust_store do
        allow(CoreTap.instance).to receive(:remote).and_return("https://example.com/other/homebrew-core")
        write_test_file(CoreTap.instance.new_formula_path("gcc"), 'raise "should not be evaluated"')

        expect { livecheck.resolve_livecheck_reference(cross_gcc) }.to raise_error(Homebrew::UntrustedTapError)
      end
    end

    context "when a third-party formula references a core cask" do
      let(:browser) do
        formula("browser", tap: Tap.fetch("user/tools"), url: stable_url) do
          T.bind(self, T.class_of(Formula))
          livecheck { cask "firefox" }
        end
      end
      let(:source) do
        write_test_file(mktmpdir/"firefox.rb", <<~RUBY)
          cask "firefox" do
            version "1.0"
            url "#{cask_url}"
            livecheck { url "#{livecheck_url}" }
          end
        RUBY
      end

      before do
        (Homebrew::API::HOMEBREW_CACHE_API_SOURCE/"Homebrew/homebrew-cask/abc123/Casks/f/firefox.rb")
          .make_relative_symlink(source)
        api = Hash.new { {} }
        api["cask_tap_git_head"] = "abc123"
        api["casks"] = {
          "firefox" => { "version" => "1.0", "url_args" => [cask_url], "tap_string" => "homebrew/cask",
                         "ruby_source_path" => "Casks/f/firefox.rb",
                         "ruby_source_checksum" => { ":sha256" => source.sha256 } },
        }
        stub_const("Homebrew::API::HOMEBREW_CACHE_API", mktmpdir)
        allow(Utils::Curl).to receive(:curl_download) { |*_, to:, **| write_test_file(to, "{}") }
        allow(Homebrew::API).to receive(:verify_and_parse_jws).and_return([true, api])
      end

      it "uses the livecheck block from source when homebrew/cask is not tapped" do
        expect(livecheck.resolve_livecheck_reference(browser)&.first)
          .to have_attributes(tap: CoreCaskTap.instance, livecheck: have_attributes(url: livecheck_url))
      end

      it "keeps metadata download progress off terminal stdout" do
        expect do
          allow($stdout).to receive(:tty?).and_return(true)
          Homebrew::API.with_no_api_env { livecheck.resolve_livecheck_reference(browser) }
        end.not_to output.to_stdout
      end

      it "rejects a cached cask with a mismatched checksum" do
        source.write('raise "should not be evaluated"')

        expect { livecheck.resolve_livecheck_reference(browser) }.to raise_error(ChecksumMismatchError)
      end

      it "refuses an untrusted homebrew/cask checkout", :trust_store do
        allow(CoreCaskTap.instance).to receive(:remote).and_return("https://example.com/other/homebrew-cask")
        write_test_file(CoreCaskTap.instance.new_cask_path("firefox"), 'raise "should not be evaluated"')

        expect { livecheck.resolve_livecheck_reference(browser) }.to raise_error(Homebrew::UntrustedTapError)
      end
    end

    context "when a formula/cask has a `livecheck` block without formula/cask methods" do
      it "returns [nil, []]" do
        expect([livecheck.resolve_livecheck_reference(f), livecheck.resolve_livecheck_reference(c)])
          .to all(eq([nil, []]))
      end
    end
  end

  describe "::package_or_resource_name" do
    it "returns the name of a formula" do
      expect(livecheck.package_or_resource_name(f)).to eq("test")
    end

    it "returns the full name of a formula" do
      expect(livecheck.package_or_resource_name(f, full_name: true)).to eq("test")
    end

    it "returns the token of a cask" do
      expect(livecheck.package_or_resource_name(c)).to eq("test")
    end

    it "returns the full name of a cask" do
      expect(livecheck.package_or_resource_name(c, full_name: true)).to eq("test")
    end
  end

  describe "::status_hash" do
    it "returns a hash containing the livecheck status for a formula" do
      expect(livecheck.status_hash(f, "error", ["Unable to get versions"]))
        .to eq({
          formula:  "test",
          cask:     nil,
          resource: nil,
          status:   "error",
          messages: ["Unable to get versions"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        })
    end

    it "returns a hash containing the livecheck status for a resource" do
      expect(livecheck.status_hash(f.resources.first, "error", ["Unable to get versions"]))
        .to eq({
          formula:  nil,
          cask:     nil,
          resource: "foo",
          status:   "error",
          messages: ["Unable to get versions"],
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        })
    end

    it "returns a hash containing the livecheck status for a cask without messages" do
      expect(livecheck.status_hash(c, "latest"))
        .to eq({
          formula:  nil,
          cask:     "test",
          resource: nil,
          status:   "latest",
          messages: nil,
          meta:     {
            livecheck_defined: true,
            head_only:         false,
          },
        })
    end
  end

  describe "::livecheck_url_to_string" do
    let(:f_livecheck_url) do
      homepage_url_s = homepage_url
      stable_url_s = stable_url
      head_url_s = head_url
      resource_url_s = resource_url

      formula("test_livecheck_url") do
        T.bind(self, T.class_of(Formula))
        desc "Test Livecheck URL formula"
        homepage homepage_url_s
        url stable_url_s
        head head_url_s

        resource "foo" do
          url resource_url_s
          sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

          livecheck do
            url "https://brew.sh/test/releases"
            regex(/foo[._-]v?\d+(?:\.\d+)+\.t/i)
          end
        end
      end
    end

    let(:c_livecheck_url) do
      Cask::CaskLoader.from_content(+<<-RUBY)
        cask "test_livecheck_url" do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test Livecheck URL cask"
          homepage "https://brew.sh"
        end
      RUBY
    end

    it "returns a URL string when given a livecheck_url string for a formula" do
      expect(livecheck.livecheck_url_to_string(livecheck_url, f_livecheck_url)).to eq(livecheck_url)
    end

    it "returns a URL string when given a livecheck_url string for a resource" do
      expect(livecheck.livecheck_url_to_string(livecheck_url, f_livecheck_url.resources.first)).to eq(livecheck_url)
    end

    it "returns a URL symbol when given a valid livecheck_url symbol", :aggregate_failures do
      expect(livecheck.livecheck_url_to_string(:head, f_livecheck_url)).to eq(head_url)
      expect(livecheck.livecheck_url_to_string(:homepage, f_livecheck_url)).to eq(homepage_url)
      expect(livecheck.livecheck_url_to_string(:homepage, c_livecheck_url)).to eq(homepage_url)
      expect(livecheck.livecheck_url_to_string(:stable, f_livecheck_url)).to eq(stable_url)
      expect(livecheck.livecheck_url_to_string(:url, c_livecheck_url)).to eq(cask_url)
      expect(livecheck.livecheck_url_to_string(:url, f_livecheck_url.resources.first)).to eq(resource_url)
    end

    it "rejects URL symbols that do not reference a checkable URL" do
      resource = f_livecheck_url.resources.first
      [
        # Invalid symbol in any context
        [f_livecheck_url, :invalid_symbol],
        [c_livecheck_url, :invalid_symbol],
        [resource, :invalid_symbol],
        # Valid symbol in provided context but referenced URL is not present
        [build_f_stable_url_only, :head, :homepage],
        [build_c_no_checkable_urls, :homepage, :url],
        # Valid symbol but not in the provided context
        [c_livecheck_url, :head, :stable],
        [resource, :homepage],
        [f_livecheck_url, :url],
      ].each do |package, *symbols|
        symbols.each do |symbol|
          expect { livecheck.livecheck_url_to_string(symbol, package) }
            .to raise_error(ArgumentError, "`url :#{symbol}` does not reference a checkable URL")
        end
      end
    end
  end

  describe "::checkable_urls" do
    let(:f_duplicate_urls) do
      formula("test_duplicate_urls") do
        T.bind(self, T.class_of(Formula))
        desc "Test formula with a duplicate URL"
        homepage "https://github.com/Homebrew/brew.git"
        url "https://brew.sh/test-0.0.1.tgz"
        head "https://github.com/Homebrew/brew.git", branch: "main"
      end
    end

    it "returns URLs for formulae, casks and resources", :aggregate_failures do
      expect(livecheck.checkable_urls(f)).to eq([stable_url, head_url, homepage_url])
      expect(livecheck.checkable_urls(c)).to eq([cask_url, homepage_url])
      expect(livecheck.checkable_urls(f.resources.first)).to eq(["https://brew.sh/foo-1.0.tar.gz"])
    end

    it "removes duplicate URLs" do
      expect(livecheck.checkable_urls(f_duplicate_urls)).to eq([stable_url, head_url])
    end

    it "omits missing URLs", :aggregate_failures do
      expect(livecheck.checkable_urls(build_f_stable_url_only)).to eq([stable_url])
      expect(livecheck.checkable_urls(build_c_no_checkable_urls)).to eq([])
    end
  end

  describe "::use_homebrew_curl?" do
    def example_url = "https://www.example.com/test-0.0.1.tgz"

    let(:f_homebrew_curl) do
      formula("test") do
        T.bind(self, T.class_of(Formula))
        desc "Test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz", using: :homebrew_curl
        # head is deliberately omitted to exercise more of the method

        livecheck do
          url "https://formulae.brew.sh/api/formula/ruby.json"
          regex(/"stable":"(\d+(?:\.\d+)+)"/i)
        end
      end
    end

    let(:c_homebrew_curl) do
      Cask::CaskLoader.from_content(+<<-RUBY)
        cask "test" do
          version "0.0.1,2"

          url "https://brew.sh/test-0.0.1.dmg", using: :homebrew_curl
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          livecheck do
            url "https://formulae.brew.sh/api/formula/ruby.json"
            regex(/"stable":"(\d+(?:.\d+)+)"/i)
          end
        end
      RUBY
    end

    it "returns `true` when the host matches a `using: :homebrew_curl` URL", :aggregate_failures do
      expect(livecheck.use_homebrew_curl?(f_homebrew_curl, livecheck_url)).to be(true)
      expect(livecheck.use_homebrew_curl?(f_homebrew_curl, homepage_url)).to be(true)
      expect(livecheck.use_homebrew_curl?(f_homebrew_curl, stable_url)).to be(true)
      expect(livecheck.use_homebrew_curl?(c_homebrew_curl, livecheck_url)).to be(true)
      expect(livecheck.use_homebrew_curl?(c_homebrew_curl, homepage_url)).to be(true)
      expect(livecheck.use_homebrew_curl?(c_homebrew_curl, cask_url)).to be(true)
    end

    it "automatically uses brewed curl for matching pages" do
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
        content: '{"stable":"0.0.2"}',
      })

      expect { livecheck.latest_version(f_homebrew_curl, debug: true) }
        .to output(a_string_matching(/Homebrew curl\?: +Yes/)).to_stdout
    end

    it "returns `false` if the host differs from `using: :homebrew_curl` URLs" do
      expect([
        livecheck.use_homebrew_curl?(f_homebrew_curl, example_url),
        livecheck.use_homebrew_curl?(c_homebrew_curl, example_url),
      ]).to all(be(false))
    end

    it "returns `false` if a `using: homebrew_curl` URL is not present", :aggregate_failures do
      expect(livecheck.use_homebrew_curl?(f, livecheck_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(f, homepage_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(f, stable_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(f, example_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(c, livecheck_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(c, homepage_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(c, cask_url)).to be(false)
      expect(livecheck.use_homebrew_curl?(c, example_url)).to be(false)
    end

    it "returns `false` if the URL string does not contain a valid host" do
      expect([
        livecheck.use_homebrew_curl?(f_homebrew_curl, "test"),
        livecheck.use_homebrew_curl?(f_homebrew_curl, "https://["),
      ]).to all(be(false))
    end
  end

  describe "::latest_version" do
    def github_url = head_url.delete_suffix(".git")

    subject(:f_no_livecheck) do
      formula("test_no_livecheck") do
        T.bind(self, T.class_of(Formula))
        desc "Test formula with no `livecheck` block"
        homepage "https://github.com/Homebrew/brew"
        url "https://brew.sh/test-0.0.1.tgz"
      end
    end

    def f_throttle_days
      formula("test_throttle_days") do
        T.bind(self, T.class_of(Formula))
        desc "Test formula"
        homepage "https://brew.sh"
        url "https://brew.sh/test-0.0.1.tgz"

        livecheck do
          url :homepage
          regex(/href=.*?test[._-]v?(\d+(?:\.\d+)+)\.(?:t|dmg)/i)
          throttle days: 1
        end
      end
    end

    def c_throttle_days
      Cask::CaskLoader.from_content(+<<-RUBY)
        cask "test_throttle_days" do
          version "0.0.1"

          url "https://brew.sh/test-0.0.1.tgz"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          livecheck do
            url :homepage
            regex(/href=.*?test[._-]v?(\\d+(?:\\.\\d+)+)\\.(?:t|dmg)/i)
            throttle days: 1
          end
        end
      RUBY
    end

    def base_content
      <<~HTML
        <a href="test-0.0.1.tgz">0.0.1</a>
        <a href="test-0.0.2.tgz">0.0.2</a>
      HTML
    end

    def git_content
      <<~EOS
        ed9942fbd1ec4243f0a92ab8f9b2411c8b1fb091\trefs/tags/1.2.3
      EOS
    end

    context "with terminal control characters" do
      def terminal_control_version = "0.0.2\e]0;changed-title\a"

      def f_terminal_control_version
        formula("terminal_control_version") do
          T.bind(self, T.class_of(Formula))
          desc "Formula with terminal controls in an upstream version"
          url "https://brew.sh/terminal-control-version-0.0.1.tgz"

          livecheck do
            url :stable
            regex(/terminal-control-version-(.+)\.tgz/i)
          end
        end
      end

      before do
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: %Q(<a href="terminal-control-version-#{terminal_control_version}.tgz">Download</a>),
        })
      end

      it "renders upstream terminal controls inert in human-readable output" do
        expect { livecheck.run_checks([f_terminal_control_version], debug: true, verbose: true) }
          .not_to output(/[\e\a\r]/).to_stdout
      end

      it "preserves upstream control characters as JSON data" do
        expected = JSON.pretty_generate([
          {
            formula: "terminal_control_version",
            version: {
              current:             "0.0.1",
              latest:              terminal_control_version,
              outdated:            true,
              newer_than_upstream: false,
            },
          },
        ])

        expect { livecheck.run_checks([f_terminal_control_version], json: true) }
          .to output("#{expected}\n").to_stdout
      end
    end

    context "when there is no livecheck block" do
      before do
        # Only check the Git URL, so we can ensure the strategy doesn't make
        # network requests
        allow(livecheck).to receive(:checkable_urls).with(f_no_livecheck).and_return([github_url])
        allow(Homebrew::Livecheck::Strategy::Git).to receive(:ls_remote_tags).and_return({ content: git_content })
      end

      it "can use a default check", :aggregate_failures do
        f_jv_version_info = livecheck.latest_version(f_no_livecheck, json: true, verbose: true)
        expect(f_jv_version_info&.dig(:meta)).not_to include(:references)
        expect(f_jv_version_info&.dig(:meta, :url, :original)).to eq(github_url)
        expect(f_jv_version_info&.dig(:meta, :url, :processed)).to eq(head_url)
        expect(f_jv_version_info&.dig(:latest)).to eq(Version.new("1.2.3"))
      end
    end

    def expect_page_content(url, options)
      expect(Homebrew::Livecheck::Strategy).to receive(:page_content)
        .at_least(:once)
        .with(url, options: Homebrew::Livecheck::Options.new(**options))
        .and_return({ content: base_content })
    end

    def expect_reference_debug(package, args, expected)
      expect { livecheck.latest_version(package, **args, debug: true) }.to output(expected).to_stdout
    end

    def expect_reference_metadata(package, args, references, **url)
      info = livecheck.latest_version(package, **args, json: true, verbose: true)
      expect(info&.dig(:meta)).to include(references:, url: include(url))
    end

    shared_context "with a referenced formula or cask" do
      subject(:f_options) do
        formula("test_options") do
          T.bind(self, T.class_of(Formula))
          desc "Test formula with `livecheck` block options"
          homepage "https://brew.sh"
          url "https://brew.sh/test-0.0.1.tgz"

          livecheck do
            url :homepage,
                homebrew_curl: true,
                post_json:     { key: "value" },
                user_agent:    :browser
            regex(/href=.*?test[._-]v?(\d+(?:\.\d+)+)\.(?:t|dmg)/i)
          end
        end
      end

      let(:c_options) do
        Cask::CaskLoader.from_content(+<<-RUBY)
          cask "test_options" do
            version "0.0.1"

            url "https://brew.sh/test-0.0.1.dmg"
            name "Test"
            desc "Test cask with `livecheck` block options"
            homepage "https://brew.sh"

            livecheck do
              url :homepage,
                  homebrew_curl: true,
                  post_json:     { key: "value" },
                  user_agent:    :browser
              regex(/href=.*?test[._-]v?(\\d+(?:\\.\\d+)+)\\.(?:t|dmg)/i)
            end
          end
        RUBY
      end

      def referencing_formula(reference, override_url: nil)
        formula("test_reference") do
          T.bind(self, T.class_of(Formula))
          desc "Test formula referencing another formula"
          homepage "https://brew.sh"
          url "https://brew.sh/test-0.0.1.tgz"

          livecheck do
            formula reference
            url override_url, post_json: { key: "overridden value" }, user_agent: :curl if override_url
          end
        end
      end
    end

    context "with options in a referenced livecheck block" do
      subject(:c_reference) do
        Cask::CaskLoader.from_content(+<<-RUBY)
          cask "test_reference" do
            version "0.0.1"

            url "https://brew.sh/test-0.0.1.dmg"
            name "Test"
            desc "Test cask referencing another cask"
            homepage "https://brew.sh"

            livecheck do
              cask "test_options"
            end
          end
        RUBY
      end

      include_context "with a referenced formula or cask"

      let(:options_hash) do
        {
          homebrew_curl: true,
          post_json:     { key: "value" },
          user_agent:    :browser,
        }
      end

      let(:expected_url) { { symbol: :homepage, original: homepage_url, options: options_hash } }

      def expect_livecheck_options(type, package, reference)
        args = { referenced_formula_or_cask: reference, livecheck_references: [reference] }
        debug_output = a_string_matching(/#{type.capitalize} Ref:\s+test_options/)
                       .and(matching(/URL \(homepage\):\s+#{homepage_url}/))
                       .and(matching(/URL Options:\s+#{options_hash}/))
        expect_reference_debug(package, args, debug_output)
        expect_reference_metadata(package, args, [{ type => "test_options" }], **expected_url)
      end

      it "uses options from the referenced `livecheck` block", :aggregate_failures do
        expect_page_content(homepage_url, options_hash)
        expect_livecheck_options(:formula, referencing_formula("test_options"), f_options)
        expect_livecheck_options(:cask, c_reference, c_options)
      end
    end

    context "with an overridden reference URL" do
      subject(:expected_output) do
        a_string_matching(/Formula Ref:\s+test_options/)
          .and(matching(/URL:\s+#{overridden_url}/))
          .and(matching(/URL Options:\s+#{options_hash}/))
      end

      include_context "with a referenced formula or cask"

      def overridden_url = "https://brew.sh/test-override-referenced-url/"

      let(:f_reference_with_overrides) { referencing_formula("test_options", override_url: overridden_url) }

      let(:options_hash) do
        {
          homebrew_curl: true,
          post_json:     { key: "overridden value" },
          user_agent:    :curl,
        }
      end

      it "merges options from the initial `livecheck` block into referenced options", :aggregate_failures do
        reference = { referenced_formula_or_cask: f_options, livecheck_references: [f_options] }
        expect_page_content(overridden_url, options_hash)
        expect_reference_debug(f_reference_with_overrides, reference, expected_output)
        expect_reference_metadata(f_reference_with_overrides, reference, [{ formula: "test_options" }],
                                  original: overridden_url, options: options_hash)
      end
    end

    context "with a reference without a livecheck block" do
      subject(:expected_output) do
        a_string_matching(/Formula Ref:\s+test_no_livecheck/)
          .and(matching(/URL:\s+#{github_url}/))
          .and(matching(/URL \(processed\):\s+#{head_url}/))
      end

      include_context "with a referenced formula or cask"

      let(:f_reference_no_livecheck) { referencing_formula("test_no_livecheck") }

      let(:reference) { { referenced_formula_or_cask: f_no_livecheck, livecheck_references: [f_no_livecheck] } }

      before do
        # Only check the Git URL, so we can ensure the strategy doesn't make
        # network requests
        allow(livecheck).to receive(:checkable_urls).with(f_no_livecheck).and_return([github_url])
        allow(Homebrew::Livecheck::Strategy::Git).to receive(:ls_remote_tags).and_return({ content: git_content })
      end

      it "uses values from a referenced package without a `livecheck` block", :aggregate_failures do
        expect_reference_debug(f_reference_no_livecheck, reference, expected_output)
        expect_reference_metadata(f_reference_no_livecheck, reference, [{ formula: "test_no_livecheck" }],
                                  original: github_url, processed: head_url)
      end
    end

    context "with a throttled formula or cask" do
      let(:f_throttle_rate) do
        formula("test_throttle_rate") do
          T.bind(self, T.class_of(Formula))
          desc "Test formula"
          homepage "https://brew.sh"
          url "https://brew.sh/test-0.0.1.tgz"

          livecheck do
            url :homepage
            regex(/href=.*?test[._-]v?(\d+(?:\.\d+)+)\.(?:t|dmg)/i)
            throttle 4
          end
        end
      end

      let(:c_throttle_rate) do
        Cask::CaskLoader.from_content(+<<-RUBY)
          cask "test_throttle_rate" do
            version "0.0.1"

            url "https://brew.sh/test-0.0.1.tgz"
            name "Test"
            desc "Test cask"
            homepage "https://brew.sh"

            livecheck do
              url :homepage
              regex(/href=.*?test[._-]v?(\\d+(?:\\.\\d+)+)\\.(?:t|dmg)/i)
              throttle 4
            end
          end
        RUBY
      end

      it "sets `latest_throttled` to the highest throttled version", :aggregate_failures do
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: <<~HTML,
            <a href="test-0.0.3.tgz">0.0.3</a>
            <a href="test-0.0.4.tgz">0.0.4</a>
            <a href="test-0.0.5.tgz">0.0.5</a>
          HTML
        })

        [
          [f_throttle_rate, { debug: true, verbose: true }, /Matched Throttled Versions:\n0.0.4 => #<Version 0.0.4>/],
          [c_throttle_rate, { debug: true }, /Matched Throttled Versions:\n0.0.4/],
        ].each do |package, options, matched|
          result = T.let(nil, T.nilable(T::Hash[Symbol, T.nilable(Version)]))
          expect { result = livecheck.latest_version(package, **options) }
            .to output(a_string_matching(/Throttle: +4 versions/).and(matching(matched))).to_stdout
          expect(result).to include(latest: Version.new("0.0.5"), latest_throttled: Version.new("0.0.4"))
        end
      end
    end

    context "when the throttle interval has not elapsed" do
      let(:latest_version) { Version.new("0.0.2") }

      before do
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: base_content })
        allow(livecheck).to receive(:throttle_interval_elapsed?).and_return(false)
      end

      it "does not set a throttled formula version", :aggregate_failures do
        f_result = T.let(nil, T.nilable(T::Hash[Symbol, T.nilable(Version)]))
        expect { f_result = livecheck.latest_version(f_throttle_days, debug: true) }
          .to output(a_string_matching(/Throttle: +1 day/)).to_stdout
        expect(f_result&.dig(:latest)).to eq(latest_version)
        expect(f_result&.dig(:latest_throttled)).to be_nil
      end

      it "does not set a throttled cask version", :aggregate_failures do
        c_result = livecheck.latest_version(c_throttle_days)
        expect(c_result&.dig(:latest)).to eq(latest_version)
        expect(c_result&.dig(:latest_throttled)).to be_nil
      end
    end

    context "when the throttle interval has elapsed" do
      before do
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: base_content })
        allow(livecheck).to receive(:throttle_interval_elapsed?).and_return(true)
      end

      let(:latest_version) { Version.new("0.0.2") }

      let(:expected_output) do
        elapsed = /Matched Throttled Versions:\n#{Regexp.escape(latest_version.to_s)} \(throttle interval elapsed\)/
        a_string_matching(/Throttle: +1 day/).and(matching(elapsed))
      end

      it "uses the latest formula version", :aggregate_failures do
        f_result = T.let(nil, T.nilable(T::Hash[Symbol, T.nilable(Version)]))
        expect do
          f_result = livecheck.latest_version(f_throttle_days, debug: true)
        end.to output(expected_output).to_stdout
        expect(f_result).to include(latest: latest_version, latest_throttled: latest_version)
      end

      it "uses the latest cask version", :aggregate_failures do
        c_result = livecheck.latest_version(c_throttle_days)
        expect(c_result&.dig(:latest)).to eq(latest_version)
        expect(c_result&.dig(:latest_throttled)).to eq(latest_version)
      end
    end
  end

  describe "::resource_version" do
    context "when the strategy block raises an exception" do
      let(:f_strategy_block_error) do
        formula("test_strategy_block_error") do
          T.bind(self, T.class_of(Formula))
          desc "Test formula with a resource strategy block that raises"
          url "https://brew.sh/test-0.0.1.tgz"

          resource "foo" do
            url "https://brew.sh/foo-1.0.tar.gz"
            sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

            livecheck do
              url "https://brew.sh/test/releases"
              regex(/foo[._-]v?\d+(?:\.\d+)+\.t/i)
              strategy :page_match do |_page|
                raise "strategy block error"
              end
            end
          end
        end
      end

      before do
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: "1.2.3" })
      end

      it "returns the error when a strategy block raises" do
        expect(livecheck.resource_version(f_strategy_block_error.resources.first, "0.0.1", json: true, quiet: true))
          .to eq({
            formula:  nil,
            cask:     nil,
            resource: "foo",
            status:   "error",
            messages: ["strategy block error"],
            meta:     {
              livecheck_defined: true,
              head_only:         false,
            },
          })
      end
    end
  end

  describe "::throttle_allows_bump?" do
    let(:version) { Version.new("1.2.3") }

    it "returns true if `throttle_rate` and `throttle_days` are nil" do
      expect(livecheck.throttle_allows_bump?(f, version)).to be(true)
    end

    it "returns true if patch version is divisible by `throttle_rate`" do
      expect([
        livecheck.throttle_allows_bump?(f, version, throttle_rate: 3),
        livecheck.throttle_allows_bump?(f, "1.2.3", throttle_rate: 3),
      ]).to all(be(true))
    end

    it "returns false if patch version is not divisible by `throttle_rate` and `throttle_days` is not set" do
      expect(livecheck.throttle_allows_bump?(f, version, throttle_rate: 5)).to be(false)
    end

    it "returns false if patch version is not divisible by `throttle_rate` and throttle interval has not elapsed" do
      allow(livecheck).to receive(:throttle_interval_elapsed?).and_return(false)
      expect(livecheck.throttle_allows_bump?(f, version, throttle_rate: 5, throttle_days: 1)).to be(false)
    end

    it "returns true if patch version is not divisible by `throttle_rate` and throttle interval has elapsed" do
      allow(livecheck).to receive(:throttle_interval_elapsed?).and_return(true)
      expect(livecheck.throttle_allows_bump?(f, version, throttle_rate: 5, throttle_days: 1)).to be(true)
    end

    it "returns false if only `throttle_days` is provided and throttle interval has not elapsed" do
      allow(livecheck).to receive(:throttle_interval_elapsed?).and_return(false)
      expect(livecheck.throttle_allows_bump?(f, version, throttle_days: 1)).to be(false)
    end

    it "returns true if only `throttle_days` is provided and throttle interval has elapsed" do
      allow(livecheck).to receive(:throttle_interval_elapsed?).and_return(true)
      expect(livecheck.throttle_allows_bump?(f, version, throttle_days: 1)).to be(true)
    end
  end

  describe "::throttle_interval_elapsed" do
    it "returns false if days is not positive" do
      expect([livecheck.throttle_interval_elapsed?(f, 0), livecheck.throttle_interval_elapsed?(f, -1)])
        .to all(be(false))
    end

    it "returns false if last_updated_timestamp can't be determined" do
      allow(livecheck).to receive(:formula_or_cask_last_updated_timestamp).and_return(nil)

      expect(livecheck.throttle_interval_elapsed?(f, 4)).to be(false)
    end

    it "returns false if throttle interval has not elapsed" do
      allow(livecheck).to receive(:formula_or_cask_last_updated_timestamp).and_return(Time.now.to_i)

      expect(livecheck.throttle_interval_elapsed?(f, 4)).to be(false)
    end

    it "returns true if throttle interval has elapsed" do
      allow(livecheck).to receive(:formula_or_cask_last_updated_timestamp).and_return(Time.now.to_i - 518400)

      expect(livecheck.throttle_interval_elapsed?(f, 4)).to be(true)
    end
  end

  describe "::formula_or_cask_last_updated_timestamp" do
    def tap_path = Pathname("/tmp/homebrew-core")
    let(:tap) { instance_double(Tap, git?: true, path: tap_path) }

    # HEAD walk (newest -> oldest):
    #   yield | rev    | version | action
    #   ------+--------+---------+-----------------------------------------
    #     1   | ddd444 |  0.0.2  | skip (in-flight PR commit, != current)
    #     2   | ccc333 |  0.0.1  | == current, version_update_revision = ccc333
    #     3   | bbb222 |  0.0.1  | == current, version_update_revision = bbb222
    #     4   | aaa111 |  0.0.0  | != current, return bbb222
    context "with several formula revisions" do
      let(:formula_versions) { instance_double(FormulaVersions) }

      let(:revisions) do
        {
          "ddd444" => "0.0.2",
          "ccc333" => "0.0.1",
          "bbb222" => "0.0.1",
          "aaa111" => "0.0.0",
        }
      end

      before do
        allow(f).to receive_messages(tap: tap, path: tap_path/"Formula/t/test.rb")
        allow(Utils::Git).to receive(:available?).and_return(true)
        allow(FormulaVersions).to receive(:new).with(f).and_return(formula_versions)

        allow(Utils).to receive(:popen_read).with(Utils::Git.git, "rev-parse", "origin/HEAD", chdir: tap_path)
                                            .and_return("ccc333\n")
        allow(formula_versions).to receive(:rev_list).with("HEAD") do |&block|
          revisions.each_key { |revision| block.call(revision, "Formula/t/test.rb") }
        end
        revisions.each do |revision, version|
          stable = instance_double(SoftwareSpec, version: Version.new(version))
          allow(formula_versions).to receive(:formula_at_revision).with(revision, "Formula/t/test.rb")
                                                                  .and_yield(instance_double(Formula, stable:))
        end
        allow(Utils).to receive(:popen_read)
          .with(Utils::Git.git, "show", "-s", "--format=%ct", "bbb222", chdir: tap_path)
          .and_return("1711731600\n")
      end

      it "uses FormulaVersions to find the latest version update commit for formulae" do
        expect(livecheck.formula_or_cask_last_updated_timestamp(f)).to eq(1711731600)
      end
    end

    it "falls back to latest file commit timestamp for casks" do
      allow(c).to receive_messages(
        tap:             tap,
        sourcefile_path: tap_path/"Casks/test.rb",
      )
      allow(Utils::Git).to receive(:available?).and_return(true)
      allow(Utils).to receive(:popen_read).and_return("1711731600\n")

      expect(livecheck.formula_or_cask_last_updated_timestamp(c)).to eq(1711731600)
    end
  end
end
