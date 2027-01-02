# typed: true
# frozen_string_literal: true

require "cask/audit"
require "utils/ast"

RSpec.describe Cask::Audit, :cask do
  sig { returns(Cask::Audit) }
  subject(:run) { audit.run! }

  def tmp_cask(name, text)
    path = mktmpdir/"#{name}.rb"
    path.open("w") do |f|
      f.write text
    end

    Cask::CaskLoader.from_path(path)
  end

  def cask_token = raise("each context must define `cask_token`")
  let(:cask) { Cask::CaskLoader.load(cask_token) }

  let(:audit_options) { {} }
  sig { returns(Cask::Audit) }
  let(:audit) { described_class.new(cask, **audit_options) }

  # Autobumps with corrections that `valid_bump?` doesn't accept are never published.
  after do
    if audit_options[:fix] && audit.errors.any? { |error| error[:corrected] }
      bumped = cask.sourcefile_path.read.sub("1.0", "1.1")
      unless Utils::AST::CaskAST.valid_bump?(cask.source, bumped, version: "1.1")
        raise "`Utils::AST::CaskAST.valid_bump?` must accept this `brew audit --fix` correction."
      end
    end
  end

  matcher :pass do
    match do |audit|
      !audit.errors?
    end

    failure_message do |audit|
      messages = audit.errors.map { |e| e.fetch(:message).inspect }.join(",")
      "expected to pass, but errored with #{messages}"
    end
  end

  matcher :error_with do |message|
    match do |audit|
      if message.is_a?(Regexp)
        Array(audit.errors).any? { |problem| message.match?(problem[:message]) }
      else
        Array(audit.errors).any? { |problem| problem[:message] == message }
      end
    end

    failure_message do |audit|
      messages = audit.errors.map { |e| e.fetch(:message).inspect }.join(",")
      outcome = audit.errors? ? "errored with #{messages}" : "passed"
      "expected to error with message #{message.inspect} but #{outcome}"
    end
  end

  describe "loading" do
    it "loads the installation checks" do
      expect(Homebrew::Install).to respond_to(:perform_preinstall_checks_once)
    end
  end

  describe "#new" do
    let(:cask) { instance_double(Cask::Cask) }

    context "when `new_cask` is specified" do
      let(:audit_options) { { new_cask: true } }

      specify do
        expect(audit).to be_online.and be_strict
      end
    end

    context "when `online` is specified" do
      let(:audit_options) { { online: true } }

      it "implies `download`" do
        expect(audit.download).to be_truthy
      end
    end

    context "when `signing` is specified" do
      let(:audit_options) { { signing: true } }

      it "implies `download`" do
        expect(audit.download).to be_truthy
      end
    end
  end

  describe "#signing_failure?" do
    let(:cask) { instance_double(Cask::Cask, staged_path: mktmpdir) }

    it "skips unquarantined packages without invoking the signing tools" do
      pkg = Cask::Artifact::Pkg.new(cask, "Example.pkg")
      allow(Cask::Quarantine).to receive(:detect).and_return(false)
      expect(audit).not_to receive(:system_command)

      audit.signing_failure?(pkg, mktmpdir, expected: false)
    end

    context "with an artifact type that has no signing check" do
      let(:cask) { Cask::Cask.new("unknown-artifact") { font "Audit.ttf" } }

      it "reports the artifact type without counting it as a signing failure", :aggregate_failures do
        allow(Cask::Quarantine).to receive(:detect).and_return(true)

        expect(audit.signing_failure?(cask.artifacts.first, mktmpdir, expected: false)).to be(false)
        expect(audit).to error_with("Unknown artifact type: Cask::Artifact::Font")
      end
    end
  end

  describe "#result" do
    subject { audit.result }

    let(:cask) { instance_double(Cask::Cask) }

    context "when there are no errors and `--strict` is not passed so we should not show anything" do
      before do
        audit.add_error("eh", strict_only: true)
      end

      it { is_expected.to be_nil }
    end

    context "when there are errors" do
      before do
        audit.add_error "bad"
      end

      it { is_expected.to include("failed") }
    end

    context "when there are errors and warnings" do
      before do
        audit.add_error "bad"
        audit.add_error("eh", strict_only: true)
      end

      it { is_expected.to include("failed") }
    end

    context "when there are errors and warnings and `--strict` is passed" do
      let(:audit_options) { { strict: true } }

      before do
        audit.add_error "very bad"
        audit.add_error("a little bit bad", strict_only: true)
      end

      it { is_expected.to include("failed") }
    end

    context "when there are warnings and `--strict` is not passed" do
      before do
        audit.add_error("a little bit bad", strict_only: true)
      end

      it { is_expected.to be_nil }
    end

    context "when there are warnings and `--strict` is passed" do
      let(:audit_options) { { strict: true } }

      before do
        audit.add_error("a little bit bad", strict_only: true)
      end

      it { is_expected.to include("failed") }
    end
  end

  describe "#cask_sparkle_min_os" do
    subject { audit.cask_sparkle_min_os }

    let(:appcast) { (TEST_FIXTURE_DIR/"cask/sparkle-min-os.xml").read }
    let(:audit_options) { { online: true } }
    let(:cask) do
      Cask::Cask.new("test-sparkle-livecheck-with-user-agent") do
        version "1.0"
        sha256 :no_check

        url "https://brew.sh/test-sparkle-livecheck-with-user-agent.zip"
        name "Test Sparkle min OS"
        homepage "https://brew.sh/"

        livecheck do
          url "https://brew.sh/appcast.xml",
              user_agent: :browser
          strategy :sparkle
        end

        app "Test Sparkle livecheck with User Agent.app"
      end
    end

    before do
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: appcast })
    end

    it { is_expected.to eq(MacOSVersion.from_symbol(:sequoia)) }

    it "passes the `livecheck` block options to `page_content`" do
      expect(Homebrew::Livecheck::Strategy).to receive(:page_content).with(
        "https://brew.sh/appcast.xml",
        options: an_object_having_attributes(user_agent: :browser),
      ).and_return({ content: appcast })

      audit.cask_sparkle_min_os
    end

    context "when not auditing online" do
      let(:audit_options) { super().merge(online: false) }

      it { is_expected.to be_nil }
    end

    context "when the cask has no `livecheck` block" do
      let(:cask) do
        Cask::Cask.new("test-no-livecheck") do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/test-no-livecheck.zip"
          name "Test no livecheck"
          homepage "https://brew.sh/"

          app "Test No livecheck.app"
        end
      end

      it { is_expected.to be_nil }
    end

    context "when the `livecheck` block doesn't use the `sparkle` strategy" do
      let(:cask) do
        Cask::Cask.new("test-non-sparkle-livecheck") do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/test-non-sparkle-livecheck.zip"
          name "Test non-Sparkle livecheck block"
          homepage "https://brew.sh/"

          livecheck do
            url "https://brew.sh/appcast.xml"
            regex(/v?(\d+(?:\.\d+)+)/i)
          end

          app "Test non-Sparkle livecheck.app"
        end
      end

      it { is_expected.to be_nil }
    end

    context "when the `livecheck` block has no `url`" do
      let(:cask) do
        Cask::Cask.new("test-sparkle-livecheck-with-no-url") do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/test-sparkle-livecheck-with-no-url.zip"
          name "Test Sparkle livecheck block with no URL"
          homepage "https://brew.sh/"

          livecheck do
            strategy :sparkle
          end

          app "Test Sparkle livecheck with No URL.app"
        end
      end

      it { is_expected.to be_nil }
    end

    context "when the `livecheck` block `url` is a symbol" do
      let(:cask) do
        Cask::Cask.new("test-sparkle-livecheck-with-symbol-url") do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/test-sparkle-livecheck-with-symbol-url.zip"
          name "Test Sparkle livecheck block with a symbol URL"
          homepage "https://brew.sh/"

          livecheck do
            url :url
            strategy :sparkle
          end

          app "Test Sparkle livecheck with Symbol URL.app"
        end
      end

      it "resolves the symbol to a URL string" do
        expect(Homebrew::Livecheck::Strategy).to receive(:page_content).with(
          "https://brew.sh/test-sparkle-livecheck-with-symbol-url.zip",
          options: anything,
        ).and_return({ content: appcast })

        audit.cask_sparkle_min_os
      end
    end

    context "when the `strategy` block uses the `items` argument" do
      let(:cask) do
        Cask::Cask.new("test-sparkle-livecheck-with-items") do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/test-sparkle-livecheck-with-items.zip"
          name "Test Sparkle livecheck block with an items strategy block"
          homepage "https://brew.sh/"

          livecheck do
            url "https://brew.sh/appcast.xml"
            strategy :sparkle do |items|
              items.map(&:nice_version)
            end
          end

          app "Test Sparkle livecheck with Items.app"
        end
      end

      it { is_expected.to be_nil }
    end

    context "when the content can't be fetched" do
      before do
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content)
          .and_return({ messages: ["cURL failed without a detectable error"] })
      end

      it { is_expected.to be_nil }
    end

    context "when the appcast can't be parsed" do
      let(:appcast) { "<rss><channel><item></channel></rss>" }

      it { is_expected.to be_nil }
    end

    context "when the appcast has no items" do
      let(:appcast) do
        <<~XML
          <?xml version="1.0" encoding="utf-8"?>
          <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
            <channel>
            </channel>
          </rss>
        XML
      end

      it { is_expected.to be_nil }
    end
  end

  describe "#run! required stanzas" do
    let(:audit_options) { { only: ["required_stanzas"] } }

    test_each(%w[version sha256 url name homepage]) do |stanza|
      context "when missing #{stanza}" do
        let(:cask_token) { "missing-#{stanza}" }

        it { is_expected.to error_with(/#{stanza} stanza is required/) }
      end
    end

    context "when a cask has only uninstall artifacts" do
      let(:cask) do
        Cask::Cask.new("uninstall-only") do
          version :latest
          sha256 :no_check
          url "https://brew.sh/foo.pkg"
          name "Uninstall Only"
          homepage "https://brew.sh/"
          uninstall pkgutil: "org.example.foo"
          zap trash: "~/Library/Caches/org.example.foo"
        end
      end

      it { is_expected.to error_with("at least one installable artifact stanza is required") }
    end

    context "when a cask has an installable artifact only on Linux" do
      let(:cask) do
        Homebrew::SimulateSystem.with(os: :sequoia, arch: :arm) do
          Cask::Cask.new("linux-only-artifact") do
            version :latest
            sha256 :no_check
            url "https://brew.sh/foo"
            name "Linux Only Artifact"
            homepage "https://brew.sh/"

            on_linux do
              binary "foo"
            end
          end
        end
      end

      it { is_expected.not_to error_with("at least one installable artifact stanza is required") }
    end
  end

  describe "#run! app_image versioned target" do
    let(:audit_options) { { only: ["appimage_versioned_target"] } }

    def error = /app_image target .* should not embed a version/

    context "when the target embeds an X.Y.Z version via the source basename" do
      let(:cask) do
        Cask::Cask.new("appimage-versioned-source") do
          version "1.2.3"
          sha256 :no_check
          url "https://brew.sh/foo"
          name "AppImage Versioned Source"
          homepage "https://brew.sh/"
          app_image "foo_#{version}_linux.AppImage"
        end
      end

      it { is_expected.to error_with(error) }
    end

    context "when an explicit target embeds an X.Y.Z version" do
      let(:cask) do
        Cask::Cask.new("appimage-versioned-target") do
          version "1.2.3"
          sha256 :no_check
          url "https://brew.sh/foo"
          name "AppImage Versioned Target"
          homepage "https://brew.sh/"
          app_image "foo.AppImage", target: "Foo-#{version}.AppImage"
        end
      end

      it { is_expected.to error_with(error) }
    end

    context "when the target is version-less" do
      let(:cask) do
        Cask::Cask.new("appimage-versionless-target") do
          version "1.2.3"
          sha256 :no_check
          url "https://brew.sh/foo"
          name "AppImage Version-less Target"
          homepage "https://brew.sh/"
          app_image "foo_#{version}.AppImage", target: "Foo.AppImage"
        end
      end

      it { is_expected.not_to error_with(error) }
    end

    context "when the target embeds only the major version" do
      let(:cask) do
        Cask::Cask.new("appimage-major-version-target") do
          version "2.1.0"
          sha256 :no_check
          url "https://brew.sh/foo"
          name "AppImage Major Version Target"
          homepage "https://brew.sh/"
          app_image "foo.AppImage", target: "Foo#{version&.major}.AppImage"
        end
      end

      it { is_expected.not_to error_with(error) }
    end

    context "when a versioned AppImage is scoped to on_linux and audited on macOS" do
      let(:cask) do
        Homebrew::SimulateSystem.with(os: :sequoia, arch: :arm) do
          Cask::Cask.new("appimage-on-linux") do
            version "1.2.3"
            sha256 :no_check
            url "https://brew.sh/foo"
            name "AppImage On Linux"
            homepage "https://brew.sh/"

            on_macos do
              app "Foo.app"
            end

            on_linux do
              app_image "foo_#{version}_linux.AppImage"
            end
          end
        end
      end

      it { is_expected.to error_with(error) }
    end
  end

  describe "#run! checking homepage availability" do
    let(:audit_options) { { online: true, only: ["homepage_https_availability"] } }
    let(:browsed) { "2025-07-27" }
    let(:cask) do
      browsed_ = browsed
      Cask::Cask.new("browsed-homepage") do
        homepage "https://brew.sh/", browsed: browsed_
      end
    end

    before { allow(Date).to receive(:today).and_return(Date.new(2026, 7, 26)) }

    it "skips homepages browsed by a human less than a year ago" do
      expect(audit).not_to receive(:validate_url_for_https_availability)
      run
    end

    context "when the homepage was browsed a year ago" do
      let(:browsed) { "2025-07-26" }

      it "audits the homepage" do
        expect(audit).to receive(:validate_url_for_https_availability)
        run
      end
    end

    context "when the homepage browser check date is in the future" do
      let(:browsed) { "2026-07-27" }

      it "audits the homepage" do
        expect(audit).to receive(:validate_url_for_https_availability)
        run
      end
    end

    context "when the tap only allows a simple user agent for the homepage" do
      let(:cask) { Cask::Cask.new("simple-user-agent", tap: CoreCaskTap.instance) { homepage "https://brew.sh/" } }

      it "checks the homepage with curl's own user agent" do
        allow(CoreCaskTap.instance).to receive(:audit_exception).and_return(nil)
        allow(CoreCaskTap.instance).to receive(:audit_exception)
          .with(:simple_user_agent_for_homepage, "simple-user-agent")
          .and_return(true)

        expect(audit).to receive(:curl_check_http_content)
          .with("https://brew.sh/", "homepage URL", hash_including(user_agents: ["curl"]))
        run
      end
    end
  end

  describe "#run! checking binary URL availability" do
    let(:audit_options) { { online: true, only: ["url_https_availability"] } }

    test_each_hash({ nil => nil, URI("https://brew.sh/") => "https://brew.sh/" }) do |referer, curl_referer|
      context "with referer #{referer.inspect}" do
        let(:cask) do
          Cask::Cask.new("binary-url") do
            url "https://brew.sh/binary.dmg", referer:
          end
        end

        it "checks the URL with referer #{curl_referer.inspect}" do
          expect(audit).to receive(:curl_check_http_content)
            .with("https://brew.sh/binary.dmg", "binary URL", user_agents: [:default], referer: curl_referer,
                                                               check_content: false, strict: false)
          run
        end
      end
    end

    context "with a secure connection audit skiplist" do
      let(:cask) { Cask::Cask.new("binary-url", tap: CoreCaskTap.instance) { url "https://brew.sh/binary.dmg" } }

      def stub_url_check(problem:, skiplisted:)
        allow(audit).to receive(:curl_check_http_content).and_return(problem)
        allow(CoreCaskTap.instance).to receive(:audit_exception)
          .with(:secure_connection_audit_skiplist, "binary-url", "https://brew.sh/binary.dmg")
          .and_return(skiplisted)
      end

      it "reports problems with URLs that are not skiplisted" do
        stub_url_check(problem: "The binary URL is not reachable", skiplisted: false)
        expect(run).to error_with("The binary URL is not reachable")
      end

      it "ignores problems with skiplisted URLs" do
        stub_url_check(problem: "The binary URL is not reachable", skiplisted: true)
        expect(run).to pass
      end

      it "reports skiplisted URLs that no longer have a problem" do
        stub_url_check(problem: nil, skiplisted: true)
        expect(run).to error_with(
          "https://brew.sh/binary.dmg is in the secure connection audit skiplist but does not need to be skipped",
        )
      end
    end
  end

  describe "#run! checking livecheck URL availability" do
    let(:audit_options) { { online: true, only: ["livecheck_https_availability"] } }
    let(:livecheck_url) { "https://brew.sh/appcast.xml" }
    let(:cask) do
      livecheck_url_ = livecheck_url
      Cask::Cask.new("livecheck-url") do
        version "1.0"
        url "https://brew.sh/livecheck-url.zip"

        livecheck do
          url livecheck_url_
          regex(/v?(\d+(?:\.\d+)+)/i)
        end
      end
    end

    def expect_livecheck_url_check
      expect(audit).to receive(:curl_check_http_content)
        .with(livecheck_url, "livecheck URL", hash_including(user_agents: [:default, :browser], check_content: true))
    end

    it "skips HTTPS URLs when livecheck works" do
      audit.livecheck_result = :auto_detected
      expect(audit).not_to receive(:curl_check_http_content)
      run
    end

    it "checks HTTPS URLs when livecheck fails" do
      audit.livecheck_result = false
      expect_livecheck_url_check
      run
    end

    context "when the livecheck URL does not use HTTPS" do
      let(:livecheck_url) { "http://brew.sh/appcast.xml" }

      it "checks the URL even when livecheck works" do
        audit.livecheck_result = :auto_detected
        expect_livecheck_url_check
        run
      end
    end
  end

  describe "#run! token validation" do
    let(:audit_options) { { strict: true, only: ["token"] } }
    let(:cask) do
      tmp_cask cask_token.to_s, <<~RUBY
        cask '#{cask_token}' do
          version '1.0'
          sha256 '8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a'
          url "https://brew.sh/"
          name 'Audit'
          homepage 'https://brew.sh/'
          app 'Audit.app'
        end
      RUBY
    end

    test_each_hash({
      "Upper-Case"     => /not contain uppercase/,
      "ascii⌘"         => /not contain non-ASCII characters/,
      "app@stuff@beta" => /not contain multiple @ symbols/,
      "app-@beta"      => /not contain a hyphen followed by an @/,
      "app@-beta"      => /not contain an @ followed by a hyphen/,
      "app stuff"      => /not contain whitespace/,
      "app--stuff"     => /not contain double hyphens/,
      "-app"           => /not contain a leading hyphen/,
      "app-"           => /not contain a trailing hyphen/,
    }) do |token, message|
      context "with token #{token.inspect}" do
        let(:cask_token) { token }

        it { is_expected.to error_with(message) }
      end
    end

    test_each(%w[app@10 app@beta]) do |token|
      context "with token #{token.inspect}" do
        let(:cask_token) { token }

        it { is_expected.to pass }
      end
    end
  end

  shared_context "with token word checks" do
    let(:cask_token) { super() }
    let(:audit_options) { { new_cask: true, only: ["token_bad_words", "reverse_migration"], online: false } }
    let(:cask) do
      tmp_cask cask_token.to_s, <<~RUBY
        cask "#{cask_token}" do
          version "1.0"
          sha256 "8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a"
          url "https://brew.sh/v\#{version}.zip"
          name "Audit"
          desc "Cask for testing tokens"
          homepage "https://brew.sh/"
          app "Audit.app"
        end
      RUBY
    end

    # Sorbet can't see the enclosing group's helper from a shared context.
    def tmp_cask(name, text) = super # rubocop:disable Lint/UselessMethodDefinition
  end

  describe "#run! token bad words" do
    include_context "with token word checks"

    test_each_hash({
      "token.app"      => /token contains .app/,
      "token-launcher" => /token mentions launcher/,
      "token-desktop"  => /token mentions desktop/,
      "token-osx"      => /token mentions platform/,
      "token-x86"      => /token mentions architecture/,
      "token-java"     => /cask token mentions framework/,
    }) do |token, message|
      context "with token #{token.inspect}" do
        let(:cask_token) { token }

        it { is_expected.to error_with(message) }
      end
    end

    context "when the token is the framework name" do
      let(:cask_token) { "java" }

      it { is_expected.to pass }
    end

    context "when a token in an official tap ends in a version designation" do
      let(:audit_options) { super().merge(only: ["token_bad_words"]) }
      let(:cask) { Cask::Cask.new("token-beta", tap: CoreCaskTap.instance) }

      it { is_expected.to error_with("cask token contains version designation 'beta'") }
    end
  end

  describe "#run! for a token listed in tap_migrations.json" do
    include_context "with token word checks"

    let(:cask_token) { "token-migrated" }

    def tap = CoreCaskTap.instance

    before do
      allow(tap).to receive(:tap_migrations).and_return({ cask_token => "homebrew/core" })
      allow(cask).to receive(:tap).and_return(tap)
    end

    context "when `new_cask` is true" do
      let(:audit_options) { super().merge(new_cask: true) }

      it "fails" do
        expect(run).to error_with("#{cask_token} is listed in tap_migrations.json")
      end
    end

    context "when `new_cask` is false" do
      let(:audit_options) { super().merge(new_cask: false) }

      it "does not fail" do
        expect(run).to pass
      end
    end
  end

  describe "#run! locale validation" do
    let(:audit_options) { { only: ["languages"] } }
    let(:cask) do
      tmp_cask "locale-cask-test", <<~RUBY
        cask 'locale-cask-test' do
          version '1.0'
          url "https://brew.sh/"
          name 'Audit'
          homepage 'https://brew.sh/'
          app 'Audit.app'

          language 'en', default: true do
            sha256 '96574251b885c12b48a3495e843e434f9174e02bb83121b578e17d9dbebf1ffb'
            'zh-CN'
          end

          language 'zh-CN' do
            sha256 '96574251b885c12b48a3495e843e434f9174e02bb83121b578e17d9dbebf1ffb'
            'zh-CN'
          end

          language 'ZH-CN' do
            sha256 '96574251b885c12b48a3495e843e434f9174e02bb83121b578e17d9dbebf1ffb'
            'zh-CN'
          end

          language 'zh-' do
            sha256 '96574251b885c12b48a3495e843e434f9174e02bb83121b578e17d9dbebf1ffb'
            'zh-CN'
          end

          language 'zh-cn' do
            sha256 '96574251b885c12b48a3495e843e434f9174e02bb83121b578e17d9dbebf1ffb'
            'zh-CN'
          end
        end
      RUBY
    end

    context "when cask locale is invalid" do
      it "error with invalid locale" do
        expect(run)
          .to error_with(/Locale 'ZH-CN' is invalid\./)
          .and error_with(/Locale 'zh-' is invalid\./)
          .and error_with(/Locale 'zh-cn' is invalid\./)
      end
    end
  end

  shared_context "with signing checks" do
    let(:audit) { super() }
    let(:audit_options) { { only: ["signing"] } }
    def tap = CoreCaskTap.instance
    let(:download_double) { instance_double(Cask::Download) }

    before do
      allow(audit).to receive_messages(download: download_double, signing?: true)
    end
  end

  describe "#run! signing checks" do
    include_context "with signing checks"

    test_each(["font 'Audit.ttf'", "qlplugin 'Audit.qlgenerator'"]) do |stanza|
      context "when cask only has `#{stanza}`" do
        let(:cask) do
          tmp_cask "signing-cask-test", <<~RUBY
            cask 'signing-cask-test' do
              version '1.0'
              url "https://brew.sh/index.html"
              #{stanza}
            end
          RUBY
        end

        it "does not fail" do
          aggregate_failures do
            expect(download_double).not_to receive(:fetch)
            expect(UnpackStrategy).not_to receive(:detect)
            expect(run).not_to error_with(/Audit\.app/)
          end
        end
      end
    end

    context "when cask only has a suite" do
      let(:audit_options) { super().merge(online: true) }
      let(:cask) do
        tmp_cask "signing-cask-test", <<~RUBY
          cask 'signing-cask-test' do
            version '1.0'
            url "https://brew.sh/"
            suite 'Audit Suite'
          end
        RUBY
      end

      it "extracts it" do
        allow(Cask::Quarantine).to receive(:available?).and_return(true)
        allow(ObjectSpace).to receive(:define_finalizer)
        allow(download_double).to receive(:fetch).and_return(Pathname.new("/tmp/test.zip"))
        expect(UnpackStrategy).to receive(:detect).and_return(nil)
        run
      end
    end

    context "when cask is using a signed artifact" do
      let(:cask) do
        tmp_cask "signing-cask-test", <<~RUBY
          cask 'signing-cask-test' do
            version '1.0'
            url "https://brew.sh/"
            pkg 'Audit.app'
          end
        RUBY
      end

      it "does not fail since no extract" do
        allow(download_double).to receive(:fetch).and_return(Pathname.new("/tmp/test.zip"))
        allow(UnpackStrategy).to receive(:detect).and_return(nil)
        expect(run).not_to error_with(/Audit\.app/)
      end
    end

    context "when quarantine support is not available" do
      let(:cask) do
        tmp_cask "signing-cask-test", <<~RUBY
          cask 'signing-cask-test' do
            version '1.0'
            url "https://brew.sh/"
            app 'Audit.app'
          end
        RUBY
      end

      before do
        allow(cask).to receive(:tap).and_return(tap)

        allow(Cask::Quarantine).to receive(:available?).and_return(false)
      end

      it "skips signing audit with warning", :aggregate_failures do
        allow(cask).to receive(:tap).and_return(tap)

        expect(audit).to receive(:odebug).with("Quarantine support is not available, skipping signing audit")
        expect(run).not_to error_with(/Signature verification failed/)
      end
    end

    context "when cask is disabled because it fails Gatekeeper checks" do
      let(:cask) do
        tmp_cask "signing-cask-test", <<~RUBY
          cask 'signing-cask-test' do
            version '1.0'
            url "https://brew.sh/"
            pkg 'Audit.pkg'
            disable! date: '2020-01-01', because: :fails_gatekeeper_check
          end
        RUBY
      end
      let(:failed_result) do
        instance_double(SystemCommand::Result, success?: false, merged_output: "not notarized")
      end

      before do
        allow(cask).to receive(:tap).and_return(tap)
        allow(Cask::Quarantine).to receive_messages(available?: true, detect: true)
        allow(audit).to receive(:system_command).and_return(failed_result)
        allow(audit).to receive(:extract_artifacts).and_yield(cask.artifacts.to_a, mktmpdir)
      end

      it "tolerates the signature verification failure" do
        expect(run).not_to error_with(/Signature verification failed/)
      end

      it "reports that the disable reason is outdated once every artifact passes" do
        allow(audit).to receive(:system_command).and_return(instance_double(SystemCommand::Result, success?: true))

        expect(run).to error_with(/failed Gatekeeper checks but all artifacts now pass!/)
      end
    end

    context "when cask is disabled for a reason other than Gatekeeper" do
      let(:cask) do
        tmp_cask "signing-cask-test", <<~RUBY
          cask 'signing-cask-test' do
            version '1.0'
            url "https://brew.sh/"
            app 'Audit.app'
            disable! date: '2020-01-01', because: :discontinued
          end
        RUBY
      end

      before do
        allow(cask).to receive(:tap).and_return(tap)
      end

      it "skips the signing audit" do
        expect(Cask::Quarantine).not_to receive(:available?)
        run
      end
    end
  end

  describe "#run! signing checks when cask has other signable artifacts" do
    include_context "with signing checks"

    let(:tmpdir) { mktmpdir }
    let(:failed_result) do
      instance_double(SystemCommand::Result, success?: false, merged_output: "rejected")
    end
    let(:cask) { signing_cask("suite 'Audit Suite'") }

    def signing_cask(artifact)
      tmp_cask "signing-cask-test", <<~RUBY
        cask 'signing-cask-test' do
          version '1.0'
          url "https://brew.sh/"
          #{artifact}
        end
      RUBY
    end

    def suite = tmpdir/"Audit Suite"

    def stub_check(command, *args, path)
      allow(audit).to receive(:system_command)
        .with(command, args: [*args, path], print_stderr: false)
        .and_return(failed_result)
    end

    before do
      allow(cask).to receive(:tap).and_return(tap)
      allow(Cask::Quarantine).to receive_messages(available?: true, detect: true)
      allow(audit).to receive(:which).with("gktool").and_return(Pathname("/usr/bin/gktool"))
      allow(audit).to receive(:system_command).and_return(instance_double(SystemCommand::Result, success?: true))
      allow(audit).to receive(:extract_artifacts).and_yield(cask.artifacts.to_a, tmpdir)
    end

    test_each_hash({
      audio_unit_plugin: "Audit.component",
      colorpicker:       "Audit.colorPicker",
      input_method:      "Audit.app",
      internet_plugin:   "Audit.plugin",
      mdimporter:        "Audit.mdimporter",
      prefpane:          "Audit.prefPane",
      screen_saver:      "Audit.saver",
      service:           "Audit.service",
      vst3_plugin:       "Audit.vst3",
      vst_plugin:        "Audit.vst",
    }) do |stanza, bundle|
      context "when the #{stanza} fails Gatekeeper" do
        let(:cask) { signing_cask("#{stanza} '#{bundle}'") }

        it "errors" do
          stub_check("gktool", "scan", tmpdir/bundle)
          expect(run).to error_with(/Signature verification failed/)
        end
      end
    end

    context "when a generic artifact bundle fails Gatekeeper" do
      let(:cask) { signing_cask("artifact 'Audit.plugin', target: '~/Library/Audit/Audit.plugin'") }

      it "errors" do
        (tmpdir/"Audit.plugin").mkpath
        stub_check("gktool", "scan", tmpdir/"Audit.plugin")
        expect(run).to error_with(/Signature verification failed/)
      end
    end

    it "errors when an app in the suite fails Gatekeeper" do
      (suite/"Good.app").mkpath
      (suite/"Bad.app").mkpath
      stub_check("gktool", "scan", suite/"Bad.app")
      expect(run).to error_with(%r{Signature verification failed for Audit Suite/Bad\.app:})
    end

    it "omits gktool progress from the error" do
      (suite/"Bad.app").mkpath
      allow(failed_result).to receive(:merged_output)
        .and_return("\rProgress: 0/2\rProgress: 6/6\nScan completed, but failed because it is not signed.\n")
      stub_check("gktool", "scan", suite/"Bad.app")
      expect(run).to error_with(/Bad\.app:\nScan completed, but failed/)
    end

    context "when the suite contains a .bundle directory" do
      def bundle = suite/".install4j/Messages.bundle"

      before do
        (bundle/"Contents/Resources/en.lproj").mkpath
        (bundle/"Contents/Resources/en.lproj/Localizable.strings").write('"hello" = "Hello";')
        allow(BinaryPathname).to receive(:wrap) { it }
        stub_check("gktool", "scan", bundle)
      end

      it "skips resource-only bundles" do
        expect(run).to pass
      end

      test_each(%w[Contents/Info.plist Info.plist]) do |plist|
        it "checks bundles with #{plist}" do
          (bundle/plist).write("plist")
          expect(run).to error_with(/Signature verification failed/)
        end
      end

      test_each([:binary_executable?, :dylib?, :mach_o_bundle?]) do |type|
        it "checks bundles containing #{type} code without an Info.plist" do
          (bundle/"Contents/code").write("code")
          binary = instance_double(Pathname, binary_executable?: false, dylib?: false, mach_o_bundle?: false)
          allow(binary).to receive(type).and_return(true)
          allow(BinaryPathname).to receive(:wrap).with(bundle/"Contents/code").and_return(binary)
          expect(run).to error_with(/Signature verification failed/)
        end
      end

      test_each(%w[app bundle plugin]) do |extension|
        it "checks .#{extension} bundles with code nested inside resource-only bundles" do
          nested = bundle/"Nested.#{extension}"
          (nested/"Contents/MacOS").mkpath
          FileUtils.install TEST_FIXTURE_DIR/"mach/a.out", nested/"Contents/MacOS/nested", mode: 0755
          allow(BinaryPathname).to receive(:wrap).with(nested/"Contents/MacOS/nested")
                                                 .and_return(instance_double(Pathname, binary_executable?: true))
          stub_check("gktool", "scan", nested)
          expect(run).to error_with(/Signature verification failed for .*Nested\.#{extension}:/)
        end
      end
    end

    it "does not check a suite without code" do
      (suite/"lib").mkpath
      FileUtils.touch suite/"lib/audit.jar"
      expect(audit).not_to receive(:system_command)
      run
    end

    it "errors when a loose executable in the suite is not notarized", :needs_macos do
      suite.mkpath
      FileUtils.install TEST_FIXTURE_DIR/"mach/a.out", suite/"audit", mode: 0755
      stub_check("codesign", "--verify", "-R=notarized", "--check-notarization", suite/"audit")
      expect(run).to error_with(%r{Signature verification failed for Audit Suite/audit:})
    end

    context "when an installer script is not notarized", :needs_macos do
      let(:cask) { signing_cask("installer script: { executable: 'audit-installer' }") }

      it "errors" do
        FileUtils.install TEST_FIXTURE_DIR/"mach/a.out", tmpdir/"audit-installer", mode: 0755
        stub_check("codesign", "--verify", "-R=notarized", "--check-notarization", tmpdir/"audit-installer")
        expect(run).to error_with(/Signature verification failed/)
      end
    end

    context "when a manual app installer fails Gatekeeper" do
      let(:cask) { signing_cask("installer manual: 'Audit Installer.app'") }

      it "errors" do
        stub_check("gktool", "scan", tmpdir/"Audit Installer.app")
        expect(run).to error_with(/Signature verification failed for Audit Installer\.app:/)
      end
    end

    context "when a manual package installer fails its assessment" do
      let(:cask) { signing_cask("installer manual: 'Audit Installer.pkg'") }

      it "errors" do
        stub_check("spctl", "--assess", "--type", "install", tmpdir/"Audit Installer.pkg")
        expect(run).to error_with(/Signature verification failed for Audit Installer\.pkg:/)
      end
    end

    context "when the cask only has a binary" do
      let(:cask) { signing_cask("binary 'audit'") }

      it "errors when the binary is not notarized" do
        FileUtils.install TEST_FIXTURE_DIR/"mach/a.out", tmpdir/"audit", mode: 0755
        stub_check("codesign", "--verify", "-R=notarized", "--check-notarization", tmpdir/"audit")
        expect(run).to error_with(/Signature verification failed for audit:/)
      end

      it "does not check shell scripts, which cannot be signed" do
        (tmpdir/"audit").write("#!/bin/sh\n")
        expect(audit).not_to receive(:system_command)
        run
      end
    end

    context "when gktool is not installed" do
      let(:cask) { signing_cask("app 'Audit.app'") }

      it "warns and skips the bundle check", :aggregate_failures do
        allow(audit).to receive(:which).with("gktool").and_return(nil)
        expect(audit).not_to receive(:system_command)

        expect { run }.to output(/gktool not found, skipping bundle signing audit/).to_stderr
        expect(audit).to pass
      end
    end
  end

  describe "#run! homepage domain age" do
    let(:audit_options) { { only: ["homepage_domain_age"], new_cask: true } }
    let(:cask) do
      Cask::Cask.new("homepage-domain-age", tap: CoreCaskTap.instance) do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/homepage-domain-age.tar.gz"
        homepage "https://brew.sh"
      end
    end

    context "when the homepage domain is newly registered" do
      def domain_problem = "`homepage` domain `brew.sh` was registered on 2026-07-01"

      before do
        allow(SharedAudits).to receive(:new_domain_problem)
          .with("https://brew.sh")
          .and_return(domain_problem)
      end

      it { is_expected.to error_with(domain_problem) }
    end

    context "when the homepage domain is established" do
      before { allow(SharedAudits).to receive(:new_domain_problem).and_return(nil) }

      it { is_expected.to pass }
    end

    context "when the cask is not new" do
      let(:audit_options) { super().merge(new_cask: false) }

      it "does not check the homepage domain", :aggregate_failures do
        expect(SharedAudits).not_to receive(:new_domain_problem)
        expect(run).to pass
      end
    end

    context "when the cask is not in an official tap" do
      let(:cask) do
        Cask::Cask.new("homepage-domain-age") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/homepage-domain-age.tar.gz"
          homepage "https://brew.sh"
        end
      end

      it "does not check the homepage domain", :aggregate_failures do
        expect(SharedAudits).not_to receive(:new_domain_problem)
        expect(run).to pass
      end
    end
  end

  describe "#run! artifact extraction" do
    let(:audit_options) { { online: true } }
    let(:cask) do
      Cask::Cask.new("artifact-extraction") do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/artifact-extraction.tar.gz"
        binary "artifact-extraction"
      end
    end

    context "when the download times out" do
      before do
        allow(audit.download).to receive(:fetch).and_raise(Timeout::Error)
        allow(ObjectSpace).to receive(:define_finalizer)
      end

      it "does not retry a failed download for extraction" do
        expect(audit.download).to receive(:fetch).once.and_raise(Timeout::Error)

        audit.audit_download
        audit.extract_artifacts
      end

      it "continues auditing when extraction attempts the download first" do
        allow(audit).to receive(:public_methods)
          .and_return([:audit_artifact_case, :audit_download, :audit_version_special_characters])
        expect(audit).to receive(:audit_version_special_characters)

        audit.run!
      end

      it "reports the failure once when extraction attempts the download first" do
        audit.extract_artifacts
        audit.audit_download

        expect(audit.errors.map { |error| error.fetch(:message) })
          .to eq(["download not possible: Timeout::Error"])
      end
    end

    it "does not read quarantine metadata when quarantine support is unavailable" do
      downloaded_path = Pathname("/tmp/artifact-extraction.tar.gz")
      container = instance_double(UnpackStrategy, dependencies: [], extract_nestedly: nil)
      allow(audit.download).to receive(:fetch).with(timeout: 600).and_return(downloaded_path)
      allow(UnpackStrategy).to receive(:detect).and_return(container)
      allow(ObjectSpace).to receive(:define_finalizer)
      allow(Cask::Installer).to receive(:new)
        .and_return(instance_double(Cask::Installer, process_rename_operations: nil))
      allow(Cask::Quarantine).to receive(:available?).and_return(false)
      expect(Cask::Quarantine).not_to receive(:system_command)

      audit.extract_artifacts
    end

    context "when the download can be unpacked" do
      let(:downloaded_path) { Pathname("/tmp/artifact-extraction.tar.gz") }
      let(:container) { instance_double(UnpackStrategy, dependencies: [], extract_nestedly: nil) }
      let(:cask) do
        Cask::Cask.new("artifact-extraction") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/artifact-extraction.tar.gz"
          container nested: "nested.dmg"
          binary "artifact-extraction"
          installer script: "install.sh"
          installer manual: "Manual Installer.app"
        end
      end

      def extracted_artifacts(**options)
        extracted = []
        audit.extract_artifacts(**options) { |artifacts, _| extracted.concat(artifacts) }
        extracted
      end

      def nested_container_path = an_object_satisfying { |path| path.basename.to_s == "nested.dmg" }

      before do
        allow(audit.download).to receive(:fetch).with(timeout: 600).and_return(downloaded_path)
        allow(UnpackStrategy).to receive(:detect).with(downloaded_path, type: nil, merge_xattrs: true)
                                                 .and_return(container)
        allow(UnpackStrategy).to receive(:detect).with(nested_container_path, merge_xattrs: true)
                                                 .and_return(instance_double(UnpackStrategy, extract_nestedly: nil))
        allow(ObjectSpace).to receive(:define_finalizer)
        allow(Cask::Installer).to receive(:new)
          .and_return(instance_double(Cask::Installer, process_rename_operations: nil))
        allow(Cask::Quarantine).to receive(:propagate)
      end

      it "omits installers unless they are asked for" do
        expect(extracted_artifacts).to eq(cask.artifacts.grep(Cask::Artifact::Binary))
      end

      it "includes manual installers when asked for them" do
        expect(extracted_artifacts(include_manual_installers: true).grep(Cask::Artifact::Installer))
          .to eq(cask.artifacts.grep(Cask::Artifact::Installer).select(&:manual_install))
      end

      it "includes every installer when asked for all signable artifacts" do
        expect(extracted_artifacts(include_all_signable_artifacts: true).grep(Cask::Artifact::Installer))
          .to eq(cask.artifacts.grep(Cask::Artifact::Installer))
      end

      it "reuses the extraction directory without downloading again", :aggregate_failures do
        expect(audit.download).to receive(:fetch).once.and_return(downloaded_path)
        extraction_directories = []

        2.times { audit.extract_artifacts { |_, tmpdir| extraction_directories << tmpdir } }

        expect(extraction_directories.uniq).to contain_exactly(a_kind_of(Pathname))
      end

      it "removes the extraction directory when it is finalised" do
        finalizers = []
        allow(ObjectSpace).to receive(:define_finalizer) { |_, finalizer| finalizers << finalizer }
        extraction_directories = []
        audit.extract_artifacts { |_, tmpdir| extraction_directories << tmpdir }

        expect { finalizers.each(&:call) }.to change { extraction_directories.map(&:exist?) }.from([true]).to([false])
      end

      it "extracts the nested container into the same directory" do
        nested_container = instance_double(UnpackStrategy)
        allow(UnpackStrategy).to receive(:detect).with(nested_container_path, merge_xattrs: true)
                                                 .and_return(nested_container)
        extraction_directories = []
        allow(container).to receive(:extract_nestedly) { |to:, **| extraction_directories << to }

        expect(nested_container).to receive(:extract_nestedly)
          .with(to: an_object_satisfying { |to| extraction_directories == [to] }, verbose: false)
        audit.extract_artifacts
      end

      # Returns the installer of the container's only dependency that is not linked yet.
      def stub_container_dependencies
        unlinked, linked = %w[unlinked linked].map { |name| formula(name, url: "https://brew.sh/#{name}-1.0.tar.gz") }
        allow(linked).to receive(:linked?).and_return(true)
        allow(container).to receive(:dependencies).and_return([unlinked, linked])
        formula_installer = instance_double(FormulaInstaller)
        allow(Homebrew::Install).to receive(:perform_preinstall_checks_once)
        allow(FormulaInstaller).to receive(:new)
          .with(unlinked, show_header: true, installed_on_request: false, verbose: false)
          .and_return(formula_installer)
        allow(Homebrew::Install).to receive(:fetch_formulae).with([formula_installer])
                                                            .and_return([formula_installer])
        formula_installer
      end

      it "installs the container's unlinked formula dependencies before unpacking", :aggregate_failures do
        formula_installer = stub_container_dependencies

        expect(formula_installer).to receive(:install).ordered
        expect(formula_installer).to receive(:finish).ordered
        expect(container).to receive(:extract_nestedly).ordered
        audit.extract_artifacts
      end
    end
  end

  describe "#run! livecheck version validation", :no_api do
    let(:audit_options) { { only: ["livecheck_version"], online: true } }

    def message = /Version '[^']*' differs from '[^']*' retrieved by livecheck\./

    context "when `@livecheck_result` is already set" do
      let(:cask_token) { "basic-cask" }

      it "returns existing `@livecheck_result` value" do
        audit.livecheck_result = :auto_detected
        expect(run).not_to error_with(message)
        audit.livecheck_result = nil
      end
    end

    context "when `cask.version` is not set" do
      let(:cask_token) { "missing-version" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has a `livecheck` block using skip" do
      let(:cask_token) { "livecheck-skip" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has a `livecheck` block referencing a Cask using skip" do
      let(:cask_token) { "livecheck-skip-reference" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask is deprecated" do
      let(:cask_token) { "livecheck-deprecated" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has a `livecheck` block referencing a deprecated Cask" do
      let(:cask_token) { "livecheck-deprecated-reference" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask is disabled" do
      let(:cask_token) { "livecheck-disabled" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has a `livecheck` block referencing a disabled Cask" do
      let(:cask_token) { "livecheck-disabled-reference" }

      it { is_expected.not_to error_with(message) }
    end

    context "when version is :latest" do
      let(:cask_token) { "livecheck-version-latest" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has a `livecheck` block referencing a Cask where version is :latest" do
      let(:cask_token) { "livecheck-version-latest-reference" }

      it { is_expected.not_to error_with(message) }
    end

    context "when url is unversioned" do
      let(:cask_token) { "livecheck-url-unversioned" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has a `livecheck` block referencing a Cask with an unversioned url" do
      let(:cask_token) { "livecheck-url-unversioned-reference" }

      it { is_expected.not_to error_with(message) }
    end

    context "when `latest_version` returns `nil`" do
      let(:cask_token) { "basic-cask" }

      it do
        allow(Homebrew::Livecheck).to receive(:latest_version).and_return(nil)
        expect(run).to error_with(message)
      end
    end

    context "when the Cask is not throttled" do
      let(:cask_token) { "basic-cask" }

      it do
        allow(Homebrew::Livecheck).to receive(:latest_version).and_return({
          latest: Version.new("1.2.3"),
        })
        expect(run).not_to error_with(message)
      end
    end

    context "when the latest npm release is in cooldown" do
      let(:cask_token) { "basic-cask" }

      before do
        allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-04T12:00:00Z"))
        cask.livecheck.url "https://registry.npmjs.org/example/-/example-1.2.3.tgz"
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: '{"version":"1.2.10"}' })
        allow(Utils::Curl).to receive_messages(
          curl_supports_fail_with_body?: true,
          curl_output:                   [<<~JSON, "", instance_double(Process::Status, success?: true)],
            {
              "time": {
                "1.2.0": "2026-03-31T00:00:00Z",
                "1.2.3": "2026-04-01T00:00:00Z",
                "1.2.4": "2026-04-03T00:00:00Z",
                "1.2.10": "2026-04-03T18:00:00Z"
              }
            }
          JSON
        )
      end

      it "accepts the bump-ready version" do
        allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-03T20:00:00Z"))
        expect(run).to pass
      end

      it "accepts the highest release allowed by both cooldown and the inherited patch throttle" do
        cask.livecheck.cask "livecheck-throttle"
        allow(cask).to receive(:version).and_return(Cask::DSL::Version.new("1.2.0"))
        expect(run).to pass
      end

      it "rejects a release excluded by the inherited patch throttle" do
        cask.livecheck.cask "livecheck-throttle"
        allow(cask).to receive(:version).and_return(Cask::DSL::Version.new("1.2.4"))
        expect(run).to error_with("Version '1.2.4' differs from '1.2.10' retrieved by livecheck.")
      end

      it "rejects an unlisted version when every newer release is in cooldown" do
        allow(cask).to receive(:version).and_return(Cask::DSL::Version.new("1.2.6"))
        expect(run).to error_with("Version '1.2.6' differs from '1.2.10' retrieved by livecheck.")
      end

      it "reports the newer bump-ready version once its cooldown expires" do
        expect(run).to error_with("Version '1.2.3' differs from '1.2.4' retrieved by livecheck.")
      end

      it "allows other patches when the local throttle interval has elapsed" do
        cask.livecheck.cask "livecheck-throttle"
        cask.livecheck.throttle days: 7
        allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(true)
        expect(run).to error_with("Version '1.2.3' differs from '1.2.4' retrieved by livecheck.")
      end

      it "rejects a historical release excluded by the strategy block" do
        cask.livecheck.strategy(:npm) { |json| json["version"] if json["version"].end_with?(".10") }
        allow(cask).to receive(:version).and_return(Cask::DSL::Version.new("1.2.4"))
        expect(run).to error_with("Version '1.2.4' differs from '1.2.10' retrieved by livecheck.")
      end

      it "selects the highest eligible npm release with an explicit default block" do
        cask.livecheck.strategy(:npm) { |json| json["version"] }
        expect(run).to error_with("Version '1.2.3' differs from '1.2.4' retrieved by livecheck.")
      end

      it "uses the historical npm package metadata when filtering releases" do
        cask.livecheck.strategy(:npm) { |json| json["version"] unless json["deprecated"] }
        allow(Utils::Curl).to receive(:curl_output)
          .and_return([<<~JSON, "", instance_double(Process::Status, success?: true)])
            {
              "time": {"1.2.3":"2026-04-01", "1.2.4":"2026-04-02", "1.2.10":"2026-04-04"},
              "versions": {"1.2.3":{"version":"1.2.3"}, "1.2.4":{"version":"1.2.4","deprecated":"Withdrawn"}}
            }
          JSON
        expect(run).to pass
      end
    end

    context "when filtering historical PyPI and RubyGems releases" do
      let(:cask_token) { "basic-cask" }

      before do
        cask.livecheck.regex(/^(\d+\.\d+\.\d*[13579])$/)
        allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-04T12:00:00Z"))
      end

      it "applies the PyPI regex to each release" do
        cask.livecheck.url "https://files.pythonhosted.org/packages/ab/cd/ef/example-1.2.3.tar.gz"
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: <<~JSON,
            {
              "info": {"version": "1.2.5"},
              "releases": {
                "1.2.3": [{"url":"example-1.2.3.tar.gz","upload_time_iso_8601":"2026-04-01T00:00:00Z"}],
                "1.2.4": [{"url":"example-1.2.4.tar.gz","upload_time_iso_8601":"2026-04-02T00:00:00Z"}],
                "1.2.5": [{"url":"example-1.2.5.tar.gz","upload_time_iso_8601":"2026-04-04T00:00:00Z"}]
              }
            }
          JSON
        })
        expect(run).to pass
      end

      it "uses the publication date of the PyPI release that supplied the captured version" do
        cask.livecheck.regex(/^(\d+\.\d+\.\d+)\.post\d+$/)
        cask.livecheck.url "https://files.pythonhosted.org/packages/ab/cd/ef/example-1.2.3.tar.gz"
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: <<~JSON,
            {
              "info": {"version": "1.2.5.post1"},
              "releases": {
                "1.2.4.post1": [{"url":"example-1.2.4.post1.tar.gz","upload_time_iso_8601":"2026-04-01T00:00:00Z"}],
                "1.2.5.post1": [{"url":"example-1.2.5.post1.tar.gz","upload_time_iso_8601":"2026-04-04T00:00:00Z"}]
              }
            }
          JSON
        })
        expect(run).to error_with("Version '1.2.3' differs from '1.2.4' retrieved by livecheck.")
      end

      it "passes each RubyGems release and the regex to the strategy block" do
        cask.livecheck.url "https://rubygems.org/downloads/example-1.2.3.gem"
        cask.livecheck.strategy(:ruby_gems) { |json, regex| json["version"][regex, 1] }
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: '{"version":"1.2.5"}' })
        allow(Utils::Curl).to receive_messages(
          curl_supports_fail_with_body?: true,
          curl_output:                   [<<~JSON, "", instance_double(Process::Status, success?: true)],
            [
              {"number":"1.2.3","platform":"ruby","created_at":"2026-04-01T00:00:00Z"},
              {"number":"1.2.4","platform":"ruby","created_at":"2026-04-02T00:00:00Z"},
              {"number":"1.2.5","platform":"ruby","created_at":"2026-04-04T00:00:00Z"}
            ]
          JSON
        )
        expect(run).to pass
      end
    end

    context "when the latest crate release is in cooldown" do
      let(:cask_token) { "basic-cask" }

      before do
        allow(DateTime).to receive(:now).and_return(DateTime.parse("2026-04-04T12:00:00Z"))
        cask.livecheck.url "https://static.crates.io/crates/example/example-1.2.3.crate"
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: <<~JSON,
            {"vers":"1.2.3","pubtime":"2026-04-01T00:00:00Z"}
            {"vers":"1.2.4","pubtime":"2026-04-04T00:00:00Z"}
          JSON
        })
      end

      it "rejects a release excluded by the livecheck regex" do
        cask.livecheck.regex(/^(\d+\.\d+\.\d*[02468])$/)
        expect(run).to error_with("Version '1.2.3' differs from '1.2.4' retrieved by livecheck.")
      end

      it "rejects a release excluded by the strategy block" do
        cask.livecheck.strategy(:crate) { |json| json["vers"] if json["vers"].end_with?(".4") }
        expect(run).to error_with("Version '1.2.3' differs from '1.2.4' retrieved by livecheck.")
      end

      it "accepts the previous release with the default Crate strategy" do
        expect(run).to pass
      end

      it "applies cooldown to the releases that supplied the captured Crate versions" do
        cask.livecheck.regex(/^(\d+\.\d+)\.\d+$/)
        allow(cask).to receive(:version).and_return(Cask::DSL::Version.new("1.2"))
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: <<~JSON,
            {"vers":"1.2.0","pubtime":"2026-04-01T00:00:00Z"}
            {"vers":"1.3.0","pubtime":"2026-04-04T00:00:00Z"}
          JSON
        })
        expect(run).to pass
      end

      it "keeps the release date when a block extracts the version of another registry entry" do
        cask.livecheck.strategy(:crate) { |json| json["version"] }
        allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({
          content: <<~JSON,
            {"vers":"1.2.4","version":"1.2.3","pubtime":"2026-04-01T00:00:00Z"}
            {"vers":"1.2.5","version":"1.2.4","pubtime":"2026-04-04T00:00:00Z"}
          JSON
        })
        expect(run).to pass
      end
    end

    context "when the Cask has a `livecheck` block using `throttle`" do
      let(:cask_token) { "livecheck-throttle" }

      it do
        allow(Homebrew::Livecheck).to receive(:latest_version).and_return({
          latest:           Version.new("1.2.6"),
          latest_throttled: Version.new("1.2.5"),
        })
        expect(run).not_to error_with(message)
      end
    end

    context "when the Cask has a `livecheck` block using `throttle days:`" do
      def cask_token = "livecheck-throttle-days"
      let(:cask) do
        tmp_cask cask_token.to_s, <<~RUBY
          cask "#{cask_token}" do
            version "1.2.5"
            sha256 "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"

            url "https://brew.sh/#{cask_token}-1.2.5.dmg"
            name "Throttle Days"
            homepage "https://brew.sh/#{cask_token}"

            livecheck do
              url :homepage
              throttle days: 7
            end

            app "#{cask_token}.app"
          end
        RUBY
      end

      it do
        allow(Homebrew::Livecheck).to receive(:latest_version).and_return({
          latest:           Version.new("1.2.6"),
          latest_throttled: Version.new("1.2.5"),
        })
        expect(run).not_to error_with(message)
      end
    end

    context "when the Cask has a `livecheck` block referencing a Cask that uses `throttle`" do
      let(:cask_token) { "livecheck-throttle-reference" }

      it do
        allow(Homebrew::Livecheck).to receive(:latest_version).and_return({
          latest:           Version.new("1.2.6"),
          latest_throttled: Version.new("1.2.5"),
        })
        expect(run).not_to error_with(message)
      end
    end

    context "when the Cask has a `livecheck` block referencing a Cask that uses `throttle days:`" do
      def cask_token = "livecheck-throttle-days-reference"
      let(:referenced_cask) do
        tmp_cask "livecheck-throttle-days-source", <<~RUBY
          cask "livecheck-throttle-days-source" do
            version "1.2.5"
            sha256 "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"

            url "https://brew.sh/livecheck-throttle-days-source-1.2.5.dmg"
            name "Throttle Days Source"
            homepage "https://brew.sh/livecheck-throttle-days-source"

            livecheck do
              url :homepage
              throttle days: 7
            end

            app "livecheck-throttle-days-source.app"
          end
        RUBY
      end
      let(:cask) do
        tmp_cask cask_token.to_s, <<~RUBY
          cask "#{cask_token}" do
            version "1.2.5"
            sha256 "8c62a2b791cf5f0da6066a0a4b6e85f62949cd60975da062df44adf887f4370b"

            url "https://brew.sh/#{cask_token}-1.2.5.dmg"
            name "Throttle Days Reference"
            homepage "https://brew.sh/#{cask_token}"

            livecheck do
              cask "livecheck-throttle-days-source"
            end

            app "#{cask_token}.app"
          end
        RUBY
      end

      it do
        allow(Homebrew::Livecheck).to receive_messages(
          resolve_livecheck_reference: [referenced_cask, nil],
          latest_version:              {
            latest:           Version.new("1.2.6"),
            latest_throttled: Version.new("1.2.5"),
          },
        )
        expect(run).not_to error_with(message)
      end
    end
  end

  describe "#run! when the Cask stanza requires uninstall" do
    let(:audit_options) { { only: ["stanza_requires_uninstall"] } }

    def message = "installer and pkg stanzas require an uninstall stanza"

    context "when the Cask does not require an uninstall" do
      let(:cask_token) { "basic-cask" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the pkg Cask has an uninstall" do
      let(:cask_token) { "with-uninstall-pkgutil" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the installer Cask has an uninstall" do
      let(:cask_token) { "installer-with-uninstall" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the installer Cask does not have an uninstall" do
      let(:cask_token) { "with-installer-manual" }

      it { is_expected.to error_with(message) }
    end

    context "when the pkg Cask does not have an uninstall" do
      let(:cask_token) { "pkg-without-uninstall" }

      it { is_expected.to error_with(message) }
    end
  end

  describe "#run! zap stanza checks" do
    def message = "only a single zap stanza is allowed"

    context "when the Cask has no zap stanza" do
      let(:cask_token) { "with-uninstall-rmdir" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has only one zap stanza" do
      let(:cask_token) { "with-zap-rmdir" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask has multiple zap stanzas" do
      let(:cask_token) { "with-zap-multi" }

      it { is_expected.to error_with(message) }
    end
  end

  describe "#run! version checks" do
    def message = "you should use version :latest instead of version 'latest'"

    context "when version is 'latest'" do
      let(:audit_options) { { only: ["no_string_version_latest"] } }
      let(:cask_token) { "version-latest-string" }

      it { is_expected.to error_with(message) }
    end

    context "when version is :latest" do
      let(:audit_options) { { only: ["sha256_no_check_if_latest"] } }
      let(:cask_token) { "version-latest-with-checksum" }

      it { is_expected.not_to error_with(message) }
    end

    context "when version contains a colon" do
      let(:audit_options) { { only: ["version_special_characters"] } }
      let(:cask_token) { "version-colon" }
      let(:message) { "version should not contain colons or slashes" }

      it { is_expected.to error_with(message) }
    end
  end

  describe "#run! sha256 checks" do
    context "when version is :latest and sha256 is not :no_check" do
      let(:audit_options) { { only: ["sha256_no_check_if_latest"] } }
      let(:cask_token) { "version-latest-with-checksum" }

      it { is_expected.to error_with("you should use sha256 :no_check when version is :latest") }
    end

    context "when sha256 is not a legal SHA-256 digest" do
      let(:audit_options) { { only: ["sha256_actually_256"] } }
      let(:cask_token) { "invalid-sha256" }

      it { is_expected.to error_with("sha256 string must be of 64 hexadecimal characters") }
    end

    context "when sha256 is 64 characters but contains a newline" do
      let(:audit_options) { { only: ["sha256_actually_256"] } }
      let(:cask_token) { "invalid-sha256-newline" }

      it { is_expected.to error_with("sha256 string must be of 64 hexadecimal characters") }
    end

    context "when sha256 is 64 characters but only one of them is hexadecimal" do
      let(:audit_options) { { only: ["sha256_actually_256"] } }
      let(:cask_token) { "invalid-sha256-hex-fragment" }

      it { is_expected.to error_with("sha256 string must be of 64 hexadecimal characters") }
    end

    context "when sha256 is sha256 for empty string" do
      let(:audit_options) { { only: ["sha256_invalid"] } }
      let(:cask_token) { "sha256-for-empty-string" }

      it { is_expected.to error_with(/cannot use the sha256 for an empty string/) }
    end

    context "when the URL is unversioned and sha256 is not :no_check" do
      let(:audit_options) { { only: ["sha256_no_check_if_unversioned"] } }
      let(:cask) do
        tmp_cask "unversioned-url", <<~RUBY
          cask "unversioned-url" do
            version "1.0"
            sha256 "8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a"
            url "https://brew.sh/unversioned-url.zip"
          end
        RUBY
      end

      it { is_expected.to error_with("Use `sha256 :no_check` when URL is unversioned.") }
    end
  end

  describe "#run! livecheck long version checks" do
    let(:audit_options) { { strict: true, only: ["livecheck_unneeded_long_version"] } }
    let(:download_url) { "https://brew.sh/long-version-1.0.zip" }
    let(:cask) do
      download_url_ = download_url
      Cask::Cask.new("long-version") do
        version "1.0,100"
        url download_url_

        livecheck do
          url "https://brew.sh/appcast.xml"
          strategy :sparkle
        end
      end
    end

    def message = /Download does not require additional version components/

    it { is_expected.to error_with(message) }

    context "when the URL uses the additional version component" do
      let(:download_url) { "https://brew.sh/long-version-1.0-100.zip" }

      it { is_expected.to pass }
    end

    context "when --strict is not passed" do
      let(:audit_options) { super().merge(strict: false) }

      it { is_expected.to pass }
    end
  end

  describe "#run! hosting with livecheck checks" do
    let(:audit_options) { { only: ["hosting_with_livecheck"] } }

    def message = /please add a livecheck/

    context "when the download does not use hosting with a livecheck" do
      let(:cask_token) { "basic-cask" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the download is hosted on SourceForge and has a livecheck" do
      let(:cask_token) { "sourceforge-with-livecheck" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the download is hosted on SourceForge and does not have a livecheck" do
      let(:cask_token) { "sourceforge-correct-url-format" }
      let(:audit_options) { super().merge(online: true) }

      it { is_expected.to error_with(message) }
    end

    context "when the download only mentions SourceForge in its query and does not have a livecheck" do
      let(:cask_token) { "sourceforge-lookalike-without-livecheck" }
      let(:audit_options) { super().merge(online: true) }

      it { is_expected.not_to error_with(message) }
    end

    context "when the download is hosted on DevMate and has a livecheck" do
      let(:cask_token) { "devmate-with-livecheck" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the download is hosted on DevMate and does not have a livecheck" do
      let(:cask_token) { "devmate-without-livecheck" }

      it { is_expected.to error_with(message) }
    end
  end

  describe "#run! latest with livecheck checks" do
    let(:audit_options) { { only: ["latest_with_livecheck"] } }

    def message = "Casks with a `livecheck` should not use `version :latest`."

    context "when the Cask is :latest and does not have a livecheck" do
      let(:cask_token) { "version-latest" }

      it { is_expected.not_to error_with(message) }
    end

    context "when the Cask is versioned and has a livecheck with skip information" do
      let(:cask_token) { "latest-with-livecheck-skip" }

      it { is_expected.to pass }
    end

    context "when the Cask is versioned and has a livecheck" do
      let(:cask_token) { "latest-with-livecheck" }

      it { is_expected.to error_with(message) }
    end
  end

  describe "#run! conflicts with" do
    let(:audit_options) { { only: ["conflicts_with"] } }

    def tap = CoreCaskTap.instance

    context "when the Cask has no conflicts" do
      let(:cask_token) { "basic-cask" }

      it { is_expected.to pass }
    end

    context "when all conflicting casks exist" do
      let(:cask) do
        tmp_cask "test-conflicts-cask", <<~RUBY
          cask 'test-conflicts-cask' do
            version '1.0'
            url "https://brew.sh/index.html"
            artifact "example.pdf", target: "/Library/Application Support/example"

            conflicts_with cask: ["foo", "bar"]
          end
        RUBY
      end

      before do
        allow(audit).to receive(:core_cask_tokens).and_return(%w[foo bar baz qux])
        allow(cask).to receive(:tap).and_return(tap)
      end

      it { is_expected.to pass }
    end

    context "when conflicting casks are missing" do
      let(:cask) do
        tmp_cask "test-conflicts-cask", <<~RUBY
          cask 'test-conflicts-cask' do
            version '1.0'
            url "https://brew.sh/index.html"
            artifact "example.pdf", target: "/Library/Application Support/example"

            conflicts_with cask: ["foo", "foo@1", "bar", "baz"]
          end
        RUBY
      end

      before do
        allow(audit).to receive(:core_cask_tokens).and_return(["foo", "baz"])
        allow(cask).to receive(:tap).and_return(tap)
      end

      it { is_expected.to error_with(/cask conflicts with non-existing cask/) }
    end

    context "when a conflicting cask is missing from the core cask tap" do
      let(:cask) do
        Cask::Cask.new("test-conflicts-cask", tap:) do
          conflicts_with cask: [
            "foo",
            "missing",
          ]
        end
      end

      before { allow(tap).to receive(:cask_tokens).and_return(["foo"]) }

      it "only reports the missing cask" do
        expect(run.errors.map { |error| error.fetch(:message) })
          .to eq(["cask conflicts with non-existing cask `missing`"])
      end
    end
  end

  describe "#run! denylist checks" do
    let(:audit_options) { { only: ["denylist"] } }

    context "when the Cask is not on the denylist" do
      let(:cask_token) { "adobe-air" }

      it { is_expected.to pass }
    end

    context "when the Cask is on the denylist and it's in the official Homebrew tap" do
      let(:cask_token) { "adobe-illustrator" }

      it { is_expected.to error_with(/#{cask_token} is not allowed: \w+/) }
    end

    context "when the Cask is on the denylist and it is outside the official Homebrew tap" do
      let(:cask_token) { "pharo" }

      it do
        allow(Homebrew::Trust).to receive(:trusted?).and_return(true)

        expect(run).to pass
      end
    end
  end

  describe "#run! latest with auto_updates checks" do
    let(:audit_options) { { only: ["latest_with_auto_updates"] } }

    context "when the Cask is :latest and does not have auto_updates" do
      let(:cask_token) { "version-latest" }

      it { is_expected.to pass }
    end

    context "when the Cask is versioned and does not have auto_updates" do
      let(:cask_token) { "basic-cask" }

      it { is_expected.to pass }
    end

    context "when the Cask is versioned and has auto_updates" do
      let(:cask_token) { "auto-updates" }

      it { is_expected.to pass }
    end

    context "when the Cask is :latest and has auto_updates" do
      let(:cask_token) { "latest-with-auto-updates" }

      it { is_expected.to error_with("Casks with `version :latest` should not use `auto_updates`.") }
    end
  end

  describe "#run! self-submission" do
    let(:audit_options) { { only: ["self_submission"], new_cask: true } }
    let(:tap) { CoreCaskTap.instance }
    let(:cask) do
      Cask::Cask.new("self-submission", tap:) do
        version "1.0"
        sha256 :no_check
        url "https://github.com/acme/app/releases/download/1.0/app.dmg"
        homepage "https://acme.io"
      end
    end

    def stub_submission(repo_owner: false, email_domain: "example.com")
      allow(SharedAudits).to receive(:self_submission_for_repo_owner?).with("acme").and_return(repo_owner)
      allow(SharedAudits).to receive(:pull_request_commit_email_domains).and_return([email_domain])
    end

    it "accepts casks submitted by other people" do
      stub_submission
      expect(run).to pass
    end

    it "reports pull request authors who own the repository" do
      stub_submission(repo_owner: true)
      expect(run).to error_with(
        "Self-submitted (the pull request author owns the `acme/app` repository). " \
        "Self-submitted casks are only accepted for exceedingly popular software. " \
        "See https://docs.brew.sh/Acceptable-Casks#self-submitted-casks",
      )
    end

    it "reports commit authors whose email address matches the homepage domain" do
      stub_submission(email_domain: "acme.io")
      expect(run).to error_with(/a commit author's email address matches the `homepage` domain `acme\.io`/)
    end

    context "when the cask is in a third-party tap" do
      let(:tap) { Tap.fetch("acme", "tap") }

      it "accepts self-submissions" do
        stub_submission(repo_owner: true)
        expect(run).to pass
      end
    end

    context "when the cask is not new" do
      let(:audit_options) { super().merge(new_cask: false) }

      it "does not check for self-submission" do
        stub_submission(repo_owner: true)
        expect(run).to pass
      end
    end
  end

  describe "#run! livecheck required" do
    let(:audit_options) { { only: ["livecheck_required"], new_cask: true } }
    let(:cask) do
      Cask::Cask.new("livecheck-required", tap: CoreCaskTap.instance) do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/livecheck-required.dmg"
        homepage "https://brew.sh"
      end
    end

    context "when the cask has no working livecheck" do
      let(:livecheck_required_problem) { "New casks must have a working `livecheck` block" }

      before do
        allow(SharedAudits).to receive(:livecheck_required_problem).with(cask)
                                                                   .and_return(livecheck_required_problem)
      end

      it { is_expected.to error_with(livecheck_required_problem) }
    end

    context "when the cask is not new" do
      let(:audit_options) { super().merge(new_cask: false) }

      it "does not check for a working livecheck" do
        expect(SharedAudits).not_to receive(:livecheck_required_problem)
        run
      end
    end

    context "when the cask uses `version :latest`" do
      let(:cask) do
        Cask::Cask.new("livecheck-required", tap: CoreCaskTap.instance) do
          version :latest
          sha256 :no_check
          url "https://brew.sh/livecheck-required.dmg"
          homepage "https://brew.sh"
        end
      end

      it "does not check for a working livecheck" do
        expect(SharedAudits).not_to receive(:livecheck_required_problem)
        run
      end
    end
  end

  describe "#run! zap required" do
    subject(:run) { Homebrew::SimulateSystem.with(os:) { audit.run! } }

    let(:audit_options) { { only: ["zap_required"] } }
    let(:os) { :sequoia }
    let(:stanzas) { nil }
    let(:cask) do
      extra_stanzas = stanzas
      Cask::Cask.new("zap-required", tap:) do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/zap-required.dmg"
        homepage "https://brew.sh"

        instance_eval(&extra_stanzas) if extra_stanzas
      end
    end

    def message = /Casks must have a `zap` stanza/
    def tap = CoreCaskTap.instance

    context "when the cask has no zap stanza" do
      it do
        expect(run).to error_with(
          /Generate one with `brew generate-zap zap-required` or use `zap :not_required`/,
        )
      end
    end

    context "when the cask is deprecated" do
      let(:stanzas) do
        proc do
          T.bind(self, Cask::DSL)
          deprecate! date: "2021-01-01", because: :discontinued
        end
      end

      it { is_expected.not_to error_with(message) }
    end

    context "when the cask is disabled" do
      let(:stanzas) do
        proc do
          T.bind(self, Cask::DSL)
          disable! date: "2021-01-01", because: :discontinued
        end
      end

      it { is_expected.not_to error_with(message) }
    end

    context "when the cask is not in an official tap" do
      def tap = nil

      it { is_expected.not_to error_with(message) }
    end

    context "when the cask has `zap :not_required`" do
      let(:stanzas) do
        proc do
          T.bind(self, Cask::DSL)
          zap :not_required
        end
      end

      it { is_expected.not_to error_with(message) }
    end

    shared_context "when the cask only has a zap stanza on macOS" do
      let(:stanzas) do
        proc do
          T.bind(self, Cask::DSL)
          on_macos do
            zap trash: "~/Library/Preferences/sh.brew.zap-required.plist"
          end
        end
      end
    end

    context "when the cask only has a zap stanza on macOS" do
      include_context "when the cask only has a zap stanza on macOS"

      it { is_expected.not_to error_with(message) }
    end

    context "when the cask only has a zap stanza on macOS and auditing Linux" do
      include_context "when the cask only has a zap stanza on macOS"

      let(:os) { :linux }

      it { is_expected.to error_with(/Add one or use `zap :not_required`/) }
    end
  end

  describe "#run! GitHub repository notability" do
    let(:audit_options) { { only: ["github_repository"], new_cask: true } }
    let(:tap) { Tap.fetch("acme", "tap") }
    let(:cask) do
      Cask::Cask.new("github-repository", tap:) do
        version "1.0"
        sha256 :no_check
        url "https://github.com/acme/app/releases/download/1.0/app.dmg"
        homepage "https://acme.io"
      end
    end

    it "applies the self-submission thresholds when a commit author's email address matches the homepage" do
      allow(SharedAudits).to receive_messages(self_submission_for_repo_owner?:   false,
                                              pull_request_commit_email_domains: ["acme.io"])

      expect(SharedAudits).to receive(:github).with("acme", "app", self_submission: true)
      run
    end

    context "when the cask is in an official tap" do
      let(:tap) { CoreCaskTap.instance }

      it "leaves self-submissions to the self-submission audit" do
        allow(SharedAudits).to receive_messages(self_submission_for_repo_owner?:   true,
                                                pull_request_commit_email_domains: ["acme.io"])

        expect(SharedAudits).to receive(:github).with("acme", "app", self_submission: false)
        run
      end
    end
  end

  describe "#run! GitHub repository archived check" do
    let(:audit_options) { { online: true, only: ["github_repository_archived"] } }
    let(:cask) do
      Cask::Cask.new("sourcegit") do
        url "https://github.com/sourcegit-scm/sourcegit/releases/download/v1.0/sourcegit.zip"
      end
    end

    it "keeps a repository name ending in git intact" do
      allow(SharedAudits).to receive(:github_repo_data).with("sourcegit-scm", "sourcegit")
                                                       .and_return({ "archived" => true })
      expect(run).to error_with("GitHub repo is archived")
    end
  end

  test_each_hash({
    "gitlab"  => ["https://gitlab.com/acme/app/-/archive/v1.0/app-v1.0.tar.gz", "GitLab repo is archived"],
    "forgejo" => ["https://codeberg.org/acme/app/archive/v1.0.tar.gz",
                  "Forgejo repository is archived since 2026-01-01"],
  }) do |forge, (download_url, message)|
    describe "#run! #{forge} repository archived check" do
      let(:audit_options) { { online: true, only: ["#{forge}_repository_archived"] } }
      let(:cask) { Cask::Cask.new("archived-repository") { url download_url } }

      it "reports archived repositories" do
        allow(SharedAudits).to receive(:"#{forge}_repo_data").with("acme", "app")
                                                             .and_return({ "archived"    => true,
                                                                           "archived_at" => "2026-01-01" })
        expect(run).to error_with(message)
      end
    end
  end

  test_each_hash({
    "github"  => "https://github.com/acme/app/releases/download/v1.0/app.dmg",
    "gitlab"  => "https://gitlab.com/acme/app/-/archive/v1.0/app-v1.0.tar.gz",
    "forgejo" => "https://codeberg.org/acme/app/archive/v1.0.tar.gz",
  }) do |forge, download_url|
    describe "#run! #{forge} prerelease check" do
      let(:audit_options) { { online: true, only: ["#{forge}_prerelease_version"] } }
      let(:cask) do
        Cask::Cask.new("prerelease") do
          version "1.0"
          url download_url
        end
      end

      it "reports release problems for the tag in the URL" do
        allow(SharedAudits).to receive(:"#{forge}_release").with("acme", "app", "v1.0", cask:)
                                                           .and_return("v1.0 is a pre-release.")
        expect(run).to error_with("v1.0 is a pre-release.")
      end
    end
  end

  test_each_hash({
    "gitlab"    => "https://gitlab.com/acme/app/-/archive/v1.0/app-v1.0.tar.gz",
    "bitbucket" => "https://bitbucket.org/acme/app/downloads/app-1.0.zip",
    "forgejo"   => "https://codeberg.org/acme/app/archive/v1.0.tar.gz",
  }) do |forge, download_url|
    describe "#run! #{forge} repository notability" do
      let(:audit_options) { { only: ["#{forge}_repository"], new_cask: true } }
      let(:cask) { Cask::Cask.new("notability") { url download_url } }

      it "reports repositories that are not notable enough for a self-submission" do
        allow(SharedAudits).to receive(:self_submission_for_repo_owner?).with("acme").and_return(true)
        allow(SharedAudits).to receive(forge.to_sym).with("acme", "app", self_submission: true)
                                                    .and_return("repository not notable enough")
        expect(run).to error_with("repository not notable enough")
      end
    end
  end

  describe "#run! Rosetta checks" do
    let(:audit_options) { { online: true, only: ["rosetta"] } }
    let(:cask) do
      Cask::Cask.new("rosetta-audit") do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/rosetta-audit.zip"
        name "Rosetta Audit"
        homepage "https://brew.sh/"
        depends_on macos: :big_sur

        binary "rosetta-audit"

        caveats do
          requires_rosetta
        end
      end
    end

    around do |example|
      Homebrew::SimulateSystem.with(os: :sequoia, arch: :arm) do
        example.run
      end
    end

    before do
      allow(Hardware::CPU).to receive(:rosetta_installed?).and_return(true)
      allow(audit).to receive(:extract_artifacts).and_yield(cask.artifacts, cask.staged_path)
      allow(audit).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: true, merged_output: "x86_64"))
    end

    shared_context "when an app executable is a script outside Contents/MacOS" do
      let(:audit) { super() }
      let(:tmpdir) { mktmpdir }

      let(:cask) do
        Cask::Cask.new("script-app") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/script-app.zip"

          app "Script.app"

          caveats do
            requires_rosetta
          end
        end
      end

      before do
        allow(audit).to receive(:extract_artifacts).and_yield(cask.artifacts, tmpdir)
        allow(audit).to receive(:system_command)
          .and_return(instance_double(SystemCommand::Result, success?: false))
      end
    end

    context "when an app executable is a script outside Contents/MacOS" do
      include_context "when an app executable is a script outside Contents/MacOS"

      it "reports a missing executable without raising" do
        expect(run.errors.map { |error| error.fetch(:message) }).to contain_exactly(/\ANo binaries in App/)
      end
    end

    context "when an app executable is a script outside Contents/MacOS with a caveat" do
      include_context "when an app executable is a script outside Contents/MacOS"

      before do
        script = tmpdir/"Script.app/Contents/Resources/start.sh"
        script.dirname.mkpath
        script.write("#!/bin/bash\n")
        script.chmod(0755)
        FileUtils.touch tmpdir/"Script.app/Contents/Info.plist"
      end

      it "does not contradict the caveat" do
        allow(audit).to receive(:system_command!)
          .and_return(instance_double(SystemCommand::Result, plist: { "CFBundleExecutable" => "Resources/start.sh" }))

        expect(run).to pass
      end
    end

    context "when lipo fails for a binary" do
      before do
        allow(audit).to receive(:system_command)
          .and_return(instance_double(SystemCommand::Result, success?: false))
      end

      it "does not contradict the caveat" do
        expect(run).to pass
      end

      it "requests debug-only lipo stderr" do
        expect(audit).to receive(:system_command).with("lipo", args: anything, print_stderr: :debug)
        run
      end
    end

    it "recognizes a suppressed requires_rosetta caveat" do
      expect(run).to pass
    end

    def stub_lipo_architectures(architectures)
      allow(audit).to receive(:system_command)
        .and_return(instance_double(SystemCommand::Result, success?: true, merged_output: architectures))
    end

    it "contradicts the caveat when no artifact requires Rosetta 2" do
      stub_lipo_architectures("x86_64 arm64")
      expect(run).to error_with("No artifacts require Rosetta 2 but the caveats say otherwise!")
    end

    it "rejects architectures that macOS no longer supports" do
      stub_lipo_architectures("i386 ppc")
      expect(run).to error_with("Artifacts architecture is no longer supported by macOS!")
    end

    context "when an app's Info.plist names no executable" do
      include_context "when an app executable is a script outside Contents/MacOS"

      it "checks the first executable in Contents/MacOS that is not a library" do
        macos_directory = tmpdir/"Script.app/Contents/MacOS"
        macos_directory.mkpath
        executables = %w[libscript.dylib script].map { |name| macos_directory/name }
        FileUtils.touch executables
        FileUtils.chmod 0755, executables

        expect(audit).to receive(:system_command)
          .with("lipo", args: ["-archs", (macos_directory/"script").to_s], print_stderr: :debug)
          .and_return(instance_double(SystemCommand::Result, success?: false))
        run
      end
    end

    context "when the cask is new" do
      let(:audit_options) { super().merge(new_cask: true) }

      it "rejects artifacts that require Rosetta 2" do
        expect(run).to error_with("New casks must not require Rosetta 2!")
      end
    end

    context "when the cask does not depend on a macOS version" do
      let(:cask) do
        Cask::Cask.new("rosetta-audit") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/rosetta-audit.zip"
          name "Rosetta Audit"
          homepage "https://brew.sh/"

          binary "rosetta-audit"
        end
      end

      it "detects artifacts that require Rosetta 2" do
        expect(run).to error_with(/requires Rosetta 2 but this is not indicated by the caveats/)
      end
    end

    context "when auditing for Linux" do
      let(:audit_options) { super().merge(new_cask: true) }

      around do |example|
        Homebrew::SimulateSystem.with(os: :linux, arch: :arm) do
          example.run
        end
      end

      it "skips the audit" do
        expect(run).to pass
      end
    end
  end

  describe "#run! artifact case checks" do
    let(:audit_options) { { online: true, only: ["artifact_case"] } }
    let(:tmpdir) { mktmpdir }
    let(:cask) do
      Cask::Cask.new("artifact-case") do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/artifact-case.zip"
        name "Artifact Case"
        homepage "https://brew.sh/"

        app "artifact case.app"
      end
    end

    before do
      allow(audit).to receive(:extract_artifacts).and_yield(cask.artifacts, tmpdir)
    end

    context "when the case matches" do
      before { (tmpdir/"artifact case.app").mkpath }

      it { is_expected.to pass }
    end

    context "when the case does not match" do
      before { (tmpdir/"Artifact Case.app").mkpath }

      it { is_expected.to error_with(/does not match the case of the extracted/) }
    end

    context "when both cases are present on disk" do
      # Both spellings cannot be created on a case-insensitive filesystem.
      before do
        allow(tmpdir).to receive(:children)
          .and_return([tmpdir/"Artifact Case.app", tmpdir/"artifact case.app"])
      end

      it { is_expected.to pass }
    end

    context "when the artifact is missing" do
      it { is_expected.to pass }
    end

    context "when a binary in the appdir has the wrong case" do
      let(:cask) do
        Cask::Cask.new("artifact-case") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/artifact-case.zip"
          name "Artifact Case"
          homepage "https://brew.sh/"

          app "Artifact Case.app"
          binary "#{appdir}/Artifact Case.app/Contents/MacOS/artifact"
        end
      end

      before do
        (tmpdir/"Artifact Case.app/Contents/MacOS").mkpath
        FileUtils.touch tmpdir/"Artifact Case.app/Contents/MacOS/Artifact"
      end

      it { is_expected.to error_with(/does not match the case of the extracted/) }
    end

    context "when fixing" do
      let(:audit_options) { super().merge(fix: true) }
      let(:cask) do
        tmp_cask "fix-artifact-case", <<~RUBY
          cask "fix-artifact-case" do
            version "1.0"
            sha256 :no_check
            url "https://brew.sh/fix-artifact-case.zip"
            name "Fix Artifact Case"
            homepage "https://brew.sh/"

            app "artifact case.app"
          end
        RUBY
      end

      before { (tmpdir/"Artifact Case.app").mkpath }

      it "corrects the case of the artifact stanza and marks the problem corrected" do
        expect([run.errors.map { |error| error[:corrected] }, cask.sourcefile_path.read])
          .to match([eq([true]), include('app "Artifact Case.app"')])
      end
    end

    context "when a manual installer has the wrong case" do
      let(:cask) do
        Cask::Cask.new("artifact-case") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/artifact-case.zip"
          name "Artifact Case"
          homepage "https://brew.sh/"

          installer manual: "Artifact Case.app"
        end
      end

      before { (tmpdir/"Artifact Case.APP").mkpath }

      it { is_expected.to error_with(/does not match the case of the extracted/) }
    end
  end

  shared_context "with minimum OS checks" do |fix: false|
    let(:audit) { super() }
    let(:audit_options) { { online: true, only: ["min_os"], fix: } }
    let(:cask) do
      Cask::Cask.new("arch-min-os") do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/arch-min-os.zip"
        name "Arch Min OS"
        homepage "https://brew.sh/"

        on_arm do
          depends_on macos: :sequoia
        end

        depends_on :macos

        app "Arch Min OS.app"
      end
    end

    before do
      allow(audit).to receive_messages(cask_bundle_min_os:  MacOSVersion.from_symbol(:sequoia),
                                       cask_sparkle_min_os: nil)
    end
  end

  describe "#run! minimum OS checks" do
    include_context "with minimum OS checks"

    context "when running on arm" do
      around do |example|
        Homebrew::SimulateSystem.with(arch: :arm) do
          example.run
        end
      end

      it { is_expected.to pass }
    end

    context "when running on intel" do
      around do |example|
        Homebrew::SimulateSystem.with(arch: :intel) do
          example.run
        end
      end

      it { is_expected.to error_with(/cask declared no minimum macOS version/) }
    end

    context "when the app requires a newer macOS but the cask declares no macOS dependency" do
      let(:cask) do
        tmp_cask "no-min-os", <<~RUBY
          cask 'no-min-os' do
            version '1.0'
            sha256 :no_check
            url 'https://brew.sh/no-min-os.zip'
            name 'No Min OS'
            homepage 'https://brew.sh/'

            on_macos do
              depends_on arch: :arm64

              app 'No Min OS.app'
            end
          end
        RUBY
      end

      it { is_expected.to error_with(/cask declared no minimum macOS version/) }
    end

    it "normalizes 10.16.0 minimum macOS to Big Sur" do
      expect(audit.normalize_min_os("10.16.0")).to eq(MacOSVersion.from_symbol(:big_sur))
    end

    it "ignores a minimum macOS that is not a version" do
      expect(audit.normalize_min_os("not-a-version")).to be_nil
    end
  end

  describe "#run! minimum OS from extracted artifacts" do
    let(:audit_options) { { online: true, only: ["min_os"] } }
    let(:tmpdir) { mktmpdir }
    let(:cask) do
      Cask::Cask.new("bundle-min-os") do
        version "1.0"
        sha256 :no_check
        url "https://brew.sh/bundle-min-os.zip"

        app "Bundle Min OS.app"
      end
    end

    def app = tmpdir/"Bundle Min OS.app"

    def sequoia_required = /\AArtifact defined :sequoia as the minimum macOS version but the cask declared /

    def stub_info_plist(bundle, plist)
      info_plist = bundle/"Contents/Info.plist"
      info_plist.dirname.mkpath
      FileUtils.touch info_plist
      allow(audit).to receive(:system_command!)
        .with("plutil", args: ["-convert", "xml1", "-o", "-", info_plist.to_s])
        .and_return(instance_double(SystemCommand::Result, plist:))
    end

    def install_main_binary(fixture)
      stub_info_plist(app, { "CFBundleExecutable" => "bundle-min-os" })
      FileUtils.install TEST_FIXTURE_DIR/"mach/#{fixture}", app/"Contents/MacOS/bundle-min-os", mode: 0755
    end

    # The fixtures only need Snow Leopard, which is too old to be worth reporting as an error.
    def detected_from_artifact = /Detected minimum macOS: \w+ \(from artifact: \w+\)/

    before do
      allow(audit).to receive(:extract_artifacts).and_yield(cask.artifacts.to_a, tmpdir)
    end

    it "reports an app that needs a newer macOS than the cask declares" do
      stub_info_plist(app, { "LSMinimumSystemVersion" => "15.0" })

      expect(run).to error_with(/#{sequoia_required}no minimum macOS version\z/)
    end

    it "prefers the app's own Info.plist to those of nested bundles" do
      stub_info_plist(app/"Contents/Frameworks/Helper.framework", { "LSMinimumSystemVersion" => "26.0" })
      stub_info_plist(app, { "LSMinimumSystemVersion" => "15.0" })

      expect(run).to error_with(sequoia_required)
    end

    context "when the Info.plist does not declare a minimum macOS" do
      before { allow(Context).to receive(:current).and_return(Context::ContextStruct.new(debug: true)) }

      it "reads it from a thin main binary" do
        install_main_binary("x86_64.dylib")

        expect { run }.to output(detected_from_artifact).to_stderr
      end

      it "reads it from the slices of a universal main binary for the audited architecture" do
        install_main_binary("fat.dylib")

        expect { Homebrew::SimulateSystem.with(arch: :intel) { run } }.to output(detected_from_artifact).to_stderr
      end

      it "finds none when a universal main binary has no slice for the audited architecture" do
        install_main_binary("fat.dylib")

        expect { Homebrew::SimulateSystem.with(arch: :arm) { run } }.not_to output(detected_from_artifact).to_stderr
      end

      it "finds none when the main executable is a script" do
        stub_info_plist(app, { "CFBundleExecutable" => "bundle-min-os" })
        (app/"Contents/MacOS").mkpath
        (app/"Contents/MacOS/bundle-min-os").write("#!/bin/sh\n")
        (app/"Contents/MacOS/bundle-min-os").chmod(0755)

        expect { run }.not_to output(detected_from_artifact).to_stderr
      end
    end

    context "when the cask sets its minimum macOS in an `on_system` block" do
      let(:cask) do
        Homebrew::SimulateSystem.with(os: :sequoia, arch: :arm) do
          Cask::Cask.new("bundle-min-os") do
            version "1.0"
            sha256 :no_check
            url "https://brew.sh/bundle-min-os.zip"

            on_sonoma :or_newer do
              app "Bundle Min OS.app"
            end
          end
        end
      end

      it "names the block as the source of the declared minimum" do
        stub_info_plist(app, { "LSMinimumSystemVersion" => "15.0" })

        expect(run).to error_with(
          /#{sequoia_required}an on_system block with a minimum macOS version of :sonoma\z/,
        )
      end
    end

    context "when the cask installs a package" do
      let(:cask) do
        Cask::Cask.new("bundle-min-os") do
          version "1.0"
          sha256 :no_check
          url "https://brew.sh/bundle-min-os.zip"

          pkg "Bundle Min OS.pkg"
        end
      end

      def stub_package_expansion(&block)
        allow(Sandbox).to receive(:capture)
          .with("pkgutil", args:        ["--expand", tmpdir/"Bundle Min OS.pkg", tmpdir/"pkg-expanded"],
                           write_paths: [tmpdir], &block)
      end

      it "reads the minimum macOS from the package's Distribution file" do
        stub_package_expansion do
          (tmpdir/"pkg-expanded").mkpath
          (tmpdir/"pkg-expanded/Distribution").write('<installer-gui-script><os-version min="15.0"/>')
        end

        expect(run).to error_with(sequoia_required)
      end

      it "ignores packages that cannot be expanded" do
        stub_package_expansion { raise ErrorDuringExecution.new(["pkgutil"], status: 1) }

        expect(run).to pass
      end
    end
  end

  describe "#run! minimum OS checks when fixing" do
    include_context "with minimum OS checks", fix: true

    let(:cask) do
      tmp_cask "fix-min-os", <<~RUBY
        cask 'fix-min-os' do
          version '1.0'
          sha256 :no_check
          url 'https://brew.sh/fix-min-os.zip'
          name 'Fix Min OS'
          homepage 'https://brew.sh/'

          app 'Fix Min OS.app'
        end
      RUBY
    end

    it "sets the minimum macOS version in the cask and marks the problem corrected" do
      expect([run.errors.map { |error| error[:corrected] }, cask.sourcefile_path.read])
        .to match([eq([true]), include("depends_on macos: :sequoia")])
    end

    it "restores the cask when the rewrite no longer loads" do
      allow(Utils::AST::CaskAST).to receive(:new).and_return(
        instance_double(Utils::AST::CaskAST,
                        update_depends_on_macos_minimum!: true,
                        process:                          "this is not a cask("),
      )
      old_contents = cask.sourcefile_path.read

      expect([run.errors.map { |error| error[:corrected] }, cask.sourcefile_path.read]).to eq([[false], old_contents])
    end

    context "when the cask sets a lower `maximum_macos`" do
      let(:cask) do
        tmp_cask "maximum-min-os", <<~RUBY
          cask 'maximum-min-os' do
            version '1.0'
            sha256 :no_check
            url 'https://brew.sh/maximum-min-os.zip'
            name 'Maximum Min OS'
            homepage 'https://brew.sh/'

            depends_on maximum_macos: :sonoma

            app 'Maximum Min OS.app'
          end
        RUBY
      end

      it "leaves the cask unchanged" do
        run

        expect(cask.sourcefile_path.read).not_to include("depends_on macos:")
      end
    end

    context "when the cask has `on_system` blocks" do
      let(:cask) do
        tmp_cask "on-system-fix-min-os", <<~RUBY
          cask 'on-system-fix-min-os' do
            version '1.0'
            sha256 :no_check
            url 'https://brew.sh/on-system-fix-min-os.zip'
            name 'On System Fix Min OS'
            homepage 'https://brew.sh/'

            on_arm do
              version '1.0-arm'
            end

            app 'On System Fix Min OS.app'
          end
        RUBY
      end

      it "leaves the cask unchanged" do
        run

        expect(cask.sourcefile_path.read).not_to include("depends_on")
      end
    end

    context "when the cask lists exact macOS versions" do
      let(:cask) do
        tmp_cask "exact-min-os", <<~RUBY
          cask 'exact-min-os' do
            version '1.0'
            sha256 :no_check
            url 'https://brew.sh/exact-min-os.zip'
            name 'Exact Min OS'
            homepage 'https://brew.sh/'

            depends_on macos: [:ventura, :sonoma]

            app 'Exact Min OS.app'
          end
        RUBY
      end

      it { is_expected.to error_with(/minimum macOS version of :ventura/) }

      it "leaves the cask unchanged" do
        run

        expect(cask.sourcefile_path.read).to include("depends_on macos: [:ventura, :sonoma]")
      end
    end

    context "when the minimum macOS version comes from an `on_system` block" do
      let(:cask) do
        tmp_cask "on-system-min-os", <<~RUBY
          cask 'on-system-min-os' do
            version '1.0'
            sha256 :no_check
            url 'https://brew.sh/on-system-min-os.zip'
            name 'On System Min OS'
            homepage 'https://brew.sh/'

            on_ventura :or_older do
              version '0.9'
            end

            app 'On System Min OS.app'
          end
        RUBY
      end

      it "leaves the cask unchanged" do
        run

        expect(cask.sourcefile_path.read).not_to include("depends_on")
      end
    end
  end

  describe "#run! minimum OS from a Sparkle appcast" do
    let(:appcast) { (TEST_FIXTURE_DIR/"cask/sparkle-min-os.xml").read }

    let(:audit_options) { { online: true, only: ["min_os"] } }
    let(:cask) do
      tmp_cask "sparkle-min-os", <<~RUBY
        cask "sparkle-min-os" do
          version "1.0"
          sha256 :no_check

          url "https://brew.sh/sparkle-min-os.zip"
          name "Sparkle Min OS"
          homepage "https://brew.sh/"

          livecheck do
            url "https://brew.sh/appcast.xml"
            strategy :sparkle
          end

          depends_on macos: :ventura

          app "Sparkle Min OS.app"
        end
      RUBY
    end

    before do
      allow(audit).to receive(:cask_bundle_min_os).and_return(nil)
      allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: appcast })
    end

    it { is_expected.to error_with(/Upstream defined :sequoia as the minimum macOS version/) }
  end

  describe "#run! preferred download URL formats" do
    let(:audit_options) { { only: ["download_url_format"] } }

    context "with incorrect SourceForge URL format" do
      let(:cask_token) { "sourceforge-incorrect-url-format" }

      it { is_expected.to error_with(/URL format incorrect/) }
    end

    context "with correct SourceForge URL format" do
      let(:cask_token) { "sourceforge-correct-url-format" }

      it { is_expected.not_to error_with(/URL format incorrect/) }
    end

    context "with correct SourceForge URL format for version :latest" do
      let(:cask_token) { "sourceforge-version-latest-correct-url-format" }

      it { is_expected.not_to error_with(/URL format incorrect/) }
    end
  end

  describe "#run! disable OSDN download url" do
    let(:audit_options) { { only: ["download_url_is_osdn"] } }
    let(:cask_token) { "osdn-urls" }

    context "when --strict is not passed" do
      it { is_expected.not_to error_with(/OSDN download urls are disabled./) }
    end

    context "when --strict is passed" do
      let(:audit_options) { super().merge(strict: true) }

      it { is_expected.to error_with(/OSDN download urls are disabled./) }
    end
  end

  describe "#run! generic artifact checks" do
    let(:audit_options) { { only: ["generic_artifacts"] } }

    context "with relative target" do
      let(:cask_token) { "generic-artifact-relative-target" }

      it { is_expected.to error_with(/target must be.*absolute/) }
    end

    context "with user-relative target" do
      let(:cask_token) { "generic-artifact-user-relative-target" }

      it { is_expected.not_to error_with(/target must be.*absolute/) }
    end

    context "with absolute target" do
      let(:cask_token) { "generic-artifact-absolute-target" }

      it { is_expected.not_to error_with(/target must be.*absolute/) }
    end
  end

  describe "#run! token conflicts" do
    let(:audit_options) { { only: ["token_conflicts"] } }
    let(:cask_token) { "with-binary" }
    let(:formula_names) { %w[with-binary other-formula] }

    before do
      allow(audit).to receive(:core_formula_names).and_return(formula_names)
    end

    context "when new cask token conflicts with a core formula" do
      let(:audit_options) { super().merge(new_cask: true) }

      it { is_expected.to error_with(/cask token conflicts/) }
    end

    context "when existing cask token conflicts with a core formula" do
      it { is_expected.not_to error_with(/cask token conflicts/) }
    end

    context "when core formula names are unavailable outside strict mode" do
      before do
        allow(audit).to receive(:core_formula_names).and_raise(RuntimeError, "API download failed")
      end

      it { is_expected.to pass }
    end

    context "when new cask token conflicts with a formula from the API" do
      let(:audit_options) { super().merge(new_cask: true) }

      before do
        allow(audit).to receive(:core_formula_names).and_call_original
        allow(CoreTap.instance).to receive(:installed?).and_return(false)
        allow(Homebrew::API).to receive(:formula_names).and_return(formula_names)
      end

      it { is_expected.to error_with(/cask token conflicts/) }
    end
  end

  describe "#run! audit of downloads" do
    let(:audit_options) { { only: ["download"] } }
    let(:cask_token) { "basic-cask" }
    let(:cask) { Cask::CaskLoader.load(cask_token) }
    let(:download_double) { instance_double(Cask::Download) }

    before do
      allow(audit).to receive(:download).and_return(download_double)
      allow(UnpackStrategy).to receive(:detect).and_return(nil)
    end

    context "when the download succeeds" do
      it "passes", :aggregate_failures do
        expect(download_double).to receive(:fetch).with(timeout: 600).and_return(Pathname.new("/tmp/test.zip"))
        expect(run).to pass
      end
    end

    context "when the download fails" do
      it "fails", :aggregate_failures do
        message = "Download Failed"
        expect(download_double).to receive(:fetch).and_raise(StandardError.new(message))
        expect(run).to error_with(/#{message}/)
      end
    end

    context "when the download times out" do
      before do
        allow(download_double).to receive(:fetch).with(timeout: 600).and_raise(Timeout::Error)
      end

      it "fails the audit" do
        expect(run).to error_with(/download not possible: .*Timeout/)
      end
    end
  end

  describe "#run! when an exception is raised" do
    let(:cask) { instance_double(Cask::Cask) }
    let(:audit_options) { { only: ["description"] } }

    it "fails the audit", :aggregate_failures do
      expect(cask).to receive(:desc).and_raise(StandardError.new)
      expect(run).to error_with(/exception while auditing/)
    end
  end

  describe "#run! checking description" do
    let(:audit_options) { { only: ["description"] } }
    let(:cask) do
      tmp_cask cask_token.to_s, <<~RUBY
        cask '#{cask_token}' do
          version '1.0'
          sha256 '8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a'
          url "https://brew.sh/"
          name 'Audit'
          homepage 'https://brew.sh/'
          app 'Audit.app'
        end
      RUBY
    end

    def cask_token = "without-description"

    test_each(%w[font-audit audit]) do |token|
      context "with homebrew/cask/#{token}" do
        let(:cask) { Cask::Cask.new(T.cast(token, String), tap: CoreCaskTap.instance) { name "Audit" } }

        it "requires a description" do
          expect(run).to error_with(/should have a description/)
        end
      end
    end

    context "when `new_cask` is true" do
      let(:audit_options) { super().merge(new_cask: true) }

      it "fails" do
        expect(run).to error_with(/should have a description/)
      end
    end

    context "when `new_cask` is false" do
      let(:audit_options) { super().merge(new_cask: false) }

      it "does not warn" do
        expect(run).not_to error_with(/should have a description/)
      end
    end

    context "with description" do
      let(:cask_token) { "with-description" }
      let(:cask) do
        tmp_cask cask_token.to_s, <<~RUBY
          cask "#{cask_token}" do
            version "1.0"
            sha256 "8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a"
            url "https://brew.sh/\#{version}.zip"
            name "Audit"
            desc "Cask Auditor"
            homepage "https://brew.sh/"
            app "Audit.app"
          end
        RUBY
      end

      it "passes" do
        expect(run).to pass
      end
    end
  end

  describe "#run! checking deprecate/disable" do
    let(:audit_options) { { only: ["deprecate_disable"] } }

    def cask_token = "deprecated-cask"

    context "when deprecate/disable is used with a valid reason" do
      let(:cask) do
        tmp_cask cask_token.to_s, <<~RUBY
          cask '#{cask_token}' do
            version "1.0"
              sha256 "8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a"
              url "https://brew.sh/foo.zip"
              name "Audit"
              desc "Cask Auditor"
              homepage "https://brew.sh/"
              app "Audit.app"
              deprecate! date: "2021-01-01", because: :foobar
          end
        RUBY
      end

      it "fails" do
        expect(run).to error_with(/foobar is not a valid deprecate! or disable! reason/)
      end
    end

    context "when deprecate/disable is used with an invalid reason" do
      let(:cask) do
        tmp_cask cask_token.to_s, <<~RUBY
          cask '#{cask_token}' do
            version "1.0"
              sha256 "8dd95daa037ac02455435446ec7bc737b34567afe9156af7d20b2a83805c1d8a"
              url "https://brew.sh/foo.zip"
              name "Audit"
              desc "Cask Auditor"
              homepage "https://brew.sh/"
              app "Audit.app"
              disable! date: "2021-01-01", because: :discontinued
          end
        RUBY
      end

      it "passes" do
        expect(run).to pass
      end
    end
  end
end
