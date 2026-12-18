# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/test"
require "sandbox"

RSpec.describe Homebrew::DevCmd::Test do
  sig { returns(Homebrew::DevCmd::Test) }
  subject(:cmd) { described_class.new(["foo"]) }

  sig { returns(Formula) }
  let(:bar) { formula("bar", url: "https://brew.sh/bar-1.0.tar.gz") }

  define_negated_matcher :not_matching, :matching

  it_behaves_like "parseable arguments"

  sig { params(with_resource: T::Boolean).returns(Formula) }
  def test_formula(with_resource: false)
    formula("foo") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/foo-1.0.tar.gz"
      if with_resource
        resource "fixture", :test do
          url "https://brew.sh/fixture-1.0.tar.gz"
        end
      end

      test { true }
    end
  end

  test_each(%w[foo foo-alias]) do |name|
    context "when core is untapped" do
      before do
        allow(CoreTap.instance).to receive(:installed?).and_return(false)
        formulae = %w[foo bar].to_h do |formula_name|
          [formula_name, { "desc" => formula_name, "homepage" => "https://brew.sh", "license" => "MIT",
                           "stable_version" => "1.0", "stable_url_args" => ["https://brew.sh/#{formula_name}-1.0.tgz"],
                           "ruby_source_checksum" => TEST_SHA256 }]
        end
        api = Hash.new { {} }.merge("formulae" => formulae, "formula_tap_git_head" => "a"*40,
                                    "formula_aliases" => { "foo-alias" => "foo", "bar-alias" => "bar" })
        allow(Homebrew::API::Internal).to receive(:fetch_packages_api!).and_return([api, false])
        %w[foo bar].each do |formula_name|
          keg = HOMEBREW_CELLAR/formula_name/"1.0"
          write_test_file(keg/AbstractTab::FILENAME, { source: { tap: "homebrew/core" } }.to_json)
          (HOMEBREW_PREFIX/"opt"/formula_name).make_relative_symlink(keg)
        end
      end

      it "tests #{name} with an aliased dependency" do
        source = write_test_file(HOMEBREW_CELLAR/"foo/1.0/.brew/foo.rb", <<~RUBY)
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            depends_on "bar-alias" => :test
            test { assert_predicate prefix, :directory? }
          end
        RUBY
        allow(Utils::GemSetup).to receive(:install_bundler_gems!)
        expect(Sandbox).to receive(:run_or_fork).with(any_args, source, "--force",
                                                      hash_including(step: "testing foo"))

        described_class.new(["--force", name]).run
      end
    end
  end

  it "refuses to test an uninstalled formula" do
    foo = test_formula
    allow(foo).to receive(:latest_version_installed?).and_return(false)

    expect { cmd.test_formula(foo) }.to output(/Testing requires the latest version of foo/).to_stderr
  end

  context "with a test resource" do
    sig { returns(T::Array[T.any(Symbol, String)]) }
    let(:events) { [] }

    test_each([false, true]) do |fetch_failed|
      context "with fetch_failed set to #{fetch_failed}" do
        before do
          foo = test_formula(with_resource: true)
          allow(cmd.args.named).to receive(:to_resolved_formulae).and_return([foo])
          allow(foo).to receive_messages(latest_version_installed?: true, linked?: true, recursive_dependencies: [])
          allow(Utils::GemSetup).to receive(:install_bundler_gems!)
          download_queue = instance_double(Homebrew::DownloadQueue,
                                           failed_downloads: fetch_failed ? [foo.resource("fixture")] : [])
          allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
          allow(download_queue).to receive(:enqueue) { |resource| events << resource.name }
          allow(download_queue).to receive(:fetch) { events << :fetch }
          allow(download_queue).to receive(:shutdown) { events << :shutdown }
          allow(Sandbox).to receive(:run_or_fork) { events << :sandbox }
        end

        it "downloads test resources before starting the sandbox" do
          cmd.run
          expect([events, Homebrew.failed?])
            .to eq([["fixture", :fetch, :shutdown, *(fetch_failed ? [] : [:sandbox])], fetch_failed])
        end
      end
    end
  end

  context "with outdated test dependencies" do
    sig { returns(Homebrew::DevCmd::Test) }
    let!(:test_cmd) { described_class.new(["foo"]) }

    before do
      foo = test_formula
      dependency = Dependency.new(bar.name)
      allow(bar).to receive(:any_version_installed?).and_return(true)
      stub_formula_loader(bar)
      allow(dependency).to receive(:installed?).and_return(false)
      allow(test_cmd.args.named).to receive(:to_resolved_formulae).and_return([foo])
      allow(foo).to receive_messages(latest_version_installed?: true, linked?: true, deps: [dependency])
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
    end

    it "asks to upgrade them" do
      expect do
        test_cmd.run
      end.to output(/foo has outdated test dependencies: bar\nUpgrade them with `brew upgrade bar`/)
        .to_stderr
    end
  end

  context "with missing and outdated test dependencies" do
    before do
      foo = test_formula
      baz = formula("baz", url: "https://brew.sh/baz-1.0.tar.gz")
      outdated_dependency = Dependency.new(bar.name)
      missing_dependency = Dependency.new(baz.name)
      allow(bar).to receive(:any_version_installed?).and_return(true)
      allow(baz).to receive(:any_version_installed?).and_return(false)
      stub_formula_loader(bar)
      stub_formula_loader(baz)
      allow(outdated_dependency).to receive(:installed?).and_return(false)
      allow(missing_dependency).to receive(:installed?).and_return(false)
      allow(cmd.args.named).to receive(:to_resolved_formulae).and_return([foo])
      allow(foo).to receive_messages(latest_version_installed?: true, linked?: true,
                                     deps: [missing_dependency, outdated_dependency])
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
    end

    it "asks to install missing dependencies and upgrade outdated ones" do
      expect { cmd.run }.to output(<<~EOS).to_stderr
        Error: foo is missing test dependencies: baz
        Install with `brew install baz`.
        Error: foo has outdated test dependencies: bar
        Upgrade them with `brew upgrade bar`.
      EOS
    end
  end

  context "with a linked formula" do
    before do
      skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?

      setup_test_formula "testball", <<~'RUBY', tab_attributes: { installed_on_request: true }
        test do
          assert_equal "test", shell_output("#{bin}/test")
          (logs/"testpath").write(testpath)
          require "socket"
          (testpath/"sockets").mkpath
          UNIXServer.open("sockets/test.sock") do
            UNIXSocket.open("sockets/test.sock", &:close)
          end
        end
      RUBY
      formula_prefix = Formula["testball"].prefix
      (formula_prefix/"bin").mkpath
      (formula_prefix/"bin/test").write <<~SH
        #!/bin/sh
        printf test
      SH
      (formula_prefix/"bin/test").chmod 0755
      HOMEBREW_LINKED_KEGS.mkpath
      (HOMEBREW_LINKED_KEGS/"testball").make_relative_symlink(formula_prefix)
    end

    it "tests a given Formula without process-listing warnings", :aggregate_failures, :integration_test do
      expect { brew "test", "--verbose", "testball", "HOMEBREW_NO_INSTALL_FROM_API" => "1" }
        .to output(a_string_matching(/Testing testball/)
          .and(not_matching(/sysmon request failed|pgrep: Cannot get process list/))).to_stdout
        .and not_to_output.to_stderr.and be_a_success
      expect(Pathname((Formula["testball"].logs/"testpath").read)).not_to exist
    end
  end

  context "when the formula test is offline", :integration_test do
    sig { returns(String) }
    let(:formula_name) { "testball_offline_test" }

    before do
      skip "Sandbox not available." unless Sandbox.available?
      skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?
      setup_test_formula formula_name, <<~RUBY, tab_attributes: { installed_on_request: true }
        deny_network_access! :test
        test do
          require "socket"
          UNIXServer.open("test.sock") do
            UNIXSocket.open("test.sock", &:close)
          end
          system "curl", "example.org"
        end
      RUBY
      HOMEBREW_LINKED_KEGS.mkpath
      (HOMEBREW_LINKED_KEGS/formula_name).make_relative_symlink(Formula[formula_name].prefix)
    end

    test_each(%w[macos linux]) do |platform|
      it "blocks network access on #{platform}", needs_linux: platform == "linux", needs_macos: platform == "macos" do
        expect { brew "test", "--verbose", formula_name, "HOMEBREW_NO_INSTALL_FROM_API" => "1" }
          .to output(/curl: \((?:6\) Could not resolve host:|7\) Failed to connect to) example\.org/).to_stdout
          .and be_a_failure
      end
    end
  end
end
