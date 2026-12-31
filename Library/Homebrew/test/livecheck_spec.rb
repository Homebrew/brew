# typed: true
# frozen_string_literal: true

require "formula"
require "livecheck"
require "livecheck/livecheck"

RSpec.describe Livecheck do
  sig { returns(Livecheck) }
  subject(:livecheck_f) { described_class.new(f.class) }

  let(:f) do
    formula do
      T.bind(self, T.class_of(Formula))
      homepage "https://brew.sh"
      url "https://brew.sh/test-0.0.1.tgz"
      head "https://github.com/Homebrew/brew.git", branch: "main"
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
      end
    RUBY
  end

  let(:livecheck_c) { described_class.new(c) }

  describe "#formula" do
    it "returns nil if not set" do
      expect(livecheck_f.formula).to be_nil
    end

    it "returns the String if set" do
      livecheck_f.formula("other-formula")
      expect(livecheck_f.formula).to eq("other-formula")
    end
  end

  describe "#cask" do
    it "returns nil if not set" do
      expect(livecheck_c.cask).to be_nil
    end

    it "returns the String if set" do
      livecheck_c.cask("other-cask")
      expect(livecheck_c.cask).to eq("other-cask")
    end
  end

  describe "#regex" do
    it "returns nil if not set" do
      expect(livecheck_f.regex).to be_nil
    end

    it "returns the Regexp if set" do
      livecheck_f.regex(/foo/)
      expect(livecheck_f.regex).to eq(/foo/)
    end
  end

  describe "#skip" do
    it "sets @skip to true when no argument is provided" do
      expect(livecheck_f).to have_attributes(skip: be(true), skip?: be(true), skip_msg: be_nil)
    end

    it "sets @skip to true and @skip_msg to the provided String", :aggregate_failures do
      expect(livecheck_f.skip("foo")).to be true
      expect(livecheck_f.skip?).to be true
      expect(livecheck_f.skip_msg).to eq("foo")
    end
  end

  describe "#skip?" do
    it "returns the value of @skip", :aggregate_failures do
      expect(livecheck_f.skip?).to be false

      livecheck_f.skip
      expect(livecheck_f.skip?).to be true
    end
  end

  describe "#strategy" do
    it "returns nil if not set" do
      expect([livecheck_f.strategy, livecheck_f.strategy_block]).to all(be_nil)
    end

    it "returns the Symbol if set" do
      livecheck_f.strategy(:page_match)
      expect(livecheck_f).to have_attributes(strategy: :page_match, strategy_block: be_nil)
    end

    it "sets `strategy_block` when provided" do
      block = proc { |page, regex| page.scan(regex).map { |match| match[0].tr("_", ".") } }
      livecheck_f.strategy(:page_match, &block)
      expect(livecheck_f).to have_attributes(strategy: :page_match, strategy_block: eq(block))
    end
  end

  describe "#strategy_matches" do
    let(:matches) { { "1.2.3" => Version.new("1.2.3") } }

    # Use the real parameters, as they're read from the (stubbed) `find_versions` and memoised.
    before do
      [Homebrew::Livecheck::Strategy::ExtractPlist, Homebrew::Livecheck::Strategy::PageMatch].each do |strategy_class|
        find_versions = strategy_class.method(:find_versions)
        parameters = (T::Utils.signature_for_method(find_versions)&.parameters || find_versions.parameters)
                     .map(&:second)
        allow(Homebrew::Livecheck).to receive(:livecheck_find_versions_parameters)
          .with(strategy_class)
          .and_return(parameters)
      end
    end

    it "runs a strategy needing a cask with the cask that owns the `livecheck` block" do
      allow(Homebrew::Livecheck::Strategy::ExtractPlist).to receive(:find_versions)
        .with(cask: c, url: "https://brew.sh/test-1.2.3.dmg", options: livecheck_c.options)
        .and_return({ matches: })

      expect(livecheck_c.strategy_matches(:extract_plist, url: "https://brew.sh/test-1.2.3.dmg")).to eq(matches)
    end

    context "with a custom page match strategy" do
      let(:c) do
        Cask::Cask.new("c-strategy") do
          version "1.2.2"

          url "https://brew.sh/test-1.2.2.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          livecheck do
            url :homepage
            strategy :page_match do |page|
              strategy_matches(:extract_plist, url: page).values
            end
          end
        end
      end

      it "is callable from a `strategy` block" do
        allow(Homebrew::Livecheck::Strategy::ExtractPlist).to receive(:find_versions)
          .with(cask: c, url: "https://brew.sh/test-1.2.3.dmg", options: c.livecheck.options)
          .and_return({ matches: })

        expect(c.livecheck.strategy_block&.call("https://brew.sh/test-1.2.3.dmg")).to eq(matches.values)
      end
    end

    it "does not pass a cask to strategies that don't use one" do
      regex = /test-(\d+(?:\.\d+)+)\.dmg/i
      allow(Homebrew::Livecheck::Strategy::PageMatch).to receive(:find_versions)
        .with(url: "https://brew.sh/test-1.2.3.dmg", regex:, options: livecheck_c.options)
        .and_return({ matches: })

      expect(livecheck_c.strategy_matches(:page_match, url: "https://brew.sh/test-1.2.3.dmg", regex:)).to eq(matches)
    end

    it "raises an error for a strategy that needs a cask outside a cask" do
      expect { livecheck_f.strategy_matches(:extract_plist, url: "https://brew.sh/test-1.2.3.dmg") }
        .to raise_error(ArgumentError, ":extract_plist can only be used in a cask")
    end

    it "raises an error for an invalid strategy" do
      expect { livecheck_c.strategy_matches(:not_a_strategy, url: "https://brew.sh/test-1.2.3.dmg") }
        .to raise_error(ArgumentError, ":not_a_strategy is not a valid strategy")
    end
  end

  describe "#throttle" do
    it "returns nil if not set" do
      expect(livecheck_f.throttle).to be_nil
    end

    it "returns the Integer if set" do
      livecheck_f.throttle(10)
      expect(livecheck_f.throttle).to eq(10)
    end

    it "sets @throttle_days to provided Integer" do
      livecheck_f.throttle(days: 1)
      expect(livecheck_f.throttle_days).to eq(1)
    end

    it "raises an ArgumentError if both `rate` and `days` arguments are provided" do
      expect { livecheck_f.throttle(10, days: 1) }.to raise_error ArgumentError
    end

    it "raises an ArgumentError if `@throttle` is set and `days` is provided" do
      livecheck_f.throttle(10)
      expect { livecheck_f.throttle(days: 1) }.to raise_error ArgumentError
    end

    it "raises an ArgumentError if `@throttle_days` is set and `rate` is provided" do
      livecheck_f.throttle(days: 1)
      expect { livecheck_f.throttle(10) }.to raise_error ArgumentError
    end
  end

  describe "#url" do
    let(:post_hash) do
      {
        empty:   "",
        boolean: "true",
        number:  "1",
        string:  "a + b = c",
      }
    end

    def url_string = "https://brew.sh"

    it "returns nil if not set" do
      expect(livecheck_f.url).to be_nil
    end

    it "returns a string when set to a string" do
      livecheck_f.url(url_string)
      expect(livecheck_f.url).to eq(url_string)
    end

    it "returns valid formula URL symbols" do
      [:head, :homepage, :stable].each do |symbol|
        livecheck_f.url(symbol)
        expect(livecheck_f.url).to eq(symbol)
      end
    end

    it "returns the cask URL symbol" do
      livecheck_c.url(:url)
      expect(livecheck_c.url).to eq(:url)
    end

    context "with multiple URL options" do
      let(:options) do
        referer_url = "https://example.com/referer"
        cookies = { "cookie_key" => "cookie_value" }
        header_str = "Accept: */*"
        # This test makes sure that we can set multiple options at once and
        # options from subsequent `url` calls are merged with existing values
        # (i.e. existing values aren't reset to `nil`). [We only call `url` once
        # in a `livecheck` block but this should technically work due to how it's
        # implemented.]
        {
          compressed:    false,
          cookies:,
          header:        header_str,
          homebrew_curl: true,
          post_form:     post_hash,
          referer:       referer_url,
          user_agent:    :browser,
        }
      end

      before { livecheck_f.url(url_string, **options) }

      it "sets all options at once" do
        expect(livecheck_f.options).to have_attributes(options)
      end

      it "switches from form data to JSON" do
        # `post_form` and `post_json` can't be set at the same time
        livecheck_f.options.post_form = nil
        livecheck_f.url(url_string, post_json: post_hash)
        expect(livecheck_f.options.post_json).to eq(post_hash)
      end

      it "accepts multiple headers" do
        header_array = ["Accept: */*", "X-Requested-With: XMLHttpRequest"]
        livecheck_f.url(url_string, header: header_array)
        expect(livecheck_f.options.header).to eq(header_array)
      end

      it "accepts a string user agent" do
        livecheck_f.url(url_string, user_agent: "Example")
        expect(livecheck_f.options.user_agent).to eq("Example")
      end
    end

    it "raises an ArgumentError if the argument isn't a valid Symbol" do
      expect do
        livecheck_f.url(:not_a_valid_symbol)
      end.to raise_error ArgumentError
    end

    it "raises an ArgumentError if `compressed: true` argument is provided" do
      expect do
        livecheck_f.url(:stable, compressed: true)
      end.to raise_error ArgumentError
    end

    it "raises an ArgumentError if `homebrew_curl: false` argument is provided" do
      expect do
        livecheck_f.url(:stable, homebrew_curl: false)
      end.to raise_error ArgumentError
    end

    it "raises an ArgumentError if both `post_form` and `post_json` arguments are provided" do
      expect do
        livecheck_f.url(:stable, post_form: post_hash, post_json: post_hash)
      end.to raise_error ArgumentError
    end

    it "raises an ArgumentError if `@options.post_form` is set and `post_json` is provided" do
      livecheck_f.url(url_string, post_form: post_hash)
      expect do
        livecheck_f.url(url_string, post_json: post_hash)
      end.to raise_error ArgumentError
    end

    it "raises an ArgumentError if `@options.post_json` is set and `post_form` is provided" do
      livecheck_f.url(url_string, post_json: post_hash)
      expect do
        livecheck_f.url(url_string, post_form: post_hash)
      end.to raise_error ArgumentError
    end
  end

  describe "#arch" do
    let(:c_arch) do
      Cask::Cask.new("c-arch") do
        arch arm: "arm", intel: "intel"

        version "0.0.1"

        url "https://brew.sh/test-0.0.1.dmg"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"

        livecheck do
          url "https://brew.sh/#{arch}"
        end
      end
    end

    test_each([:arm, :intel]) do |arch|
      it "delegates `arch` in `livecheck` block to `package_or_resource` on #{arch}" do
        Homebrew::SimulateSystem.with(arch:) do
          expect(c_arch.livecheck.url).to eq("https://brew.sh/#{arch}")
        end
      end
    end
  end

  describe "#os" do
    let(:c_os) do
      Cask::Cask.new("c-os") do
        os macos: "macos", linux: "linux"

        version "0.0.1"

        url "https://brew.sh/test-0.0.1.dmg"
        name "Test"
        desc "Test cask"
        homepage "https://brew.sh"

        livecheck do
          url "https://brew.sh/#{os}"
        end
      end
    end

    test_each([:macos, :linux]) do |os|
      it "delegates `os` in `livecheck` block to `package_or_resource` on #{os}" do
        Homebrew::SimulateSystem.with(os:) do
          expect(c_os.livecheck.url).to eq("https://brew.sh/#{os}")
        end
      end
    end
  end

  describe "#version" do
    let(:r_version) do
      Resource.new do
        url "https://brew.sh/test-0.0.1.tgz"

        livecheck do
          url "https://brew.sh/#{version}"
        end
      end
    end

    context "with a cask and formula using their own versions" do
      let(:c) do
        Cask::Cask.new("c-version") do
          version "0.0.1"

          url "https://brew.sh/test-0.0.1.dmg"
          name "Test"
          desc "Test cask"
          homepage "https://brew.sh"

          livecheck do
            url "https://brew.sh/#{version}"
          end
        end
      end

      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          homepage "https://brew.sh"
          url "https://brew.sh/test-0.0.1.tgz"

          livecheck do
            url "https://brew.sh/#{version}"
          end
        end
      end

      it "delegates `version` in `livecheck` block to `package_or_resource`" do
        url_with_version = "https://brew.sh/0.0.1"
        expect([f.livecheck.url, c.livecheck.url,
                r_version.livecheck.url]).to all(eq(url_with_version))
      end
    end
  end

  describe "#to_hash" do
    it "returns a Hash of all instance variables" do
      expect(livecheck_f.to_hash).to eq(
        {
          "options"       => Homebrew::Livecheck::Options.new.to_hash,
          "cask"          => nil,
          "formula"       => nil,
          "regex"         => nil,
          "skip"          => false,
          "skip_msg"      => nil,
          "strategy"      => nil,
          "throttle"      => nil,
          "throttle_days" => nil,
          "url"           => nil,
        },
      )
    end
  end
end
