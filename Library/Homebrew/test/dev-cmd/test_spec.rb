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

  sig { params(with_resource: T::Boolean, offline: T::Boolean).returns(Formula) }
  def test_formula(with_resource: false, offline: false)
    formula("foo") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/foo-1.0.tar.gz"
      deny_network_access! :test if offline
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
        write_test_file(HOMEBREW_CELLAR/"foo/1.0/.brew/foo.rb", 'raise "unexpected keg source"')
        source = write_test_file(mktmpdir/"foo.rb", <<~RUBY)
          class Foo < Formula
            url "https://brew.sh/foo-1.0.tgz"
            depends_on "bar-alias" => :test
            test { assert_predicate prefix, :directory? }
          end
        RUBY
        allow(Homebrew::API::Formula).to receive(:source_download_formula).with(have_attributes(name: "foo"))
                                                                          .and_return(Formulary.from_path(source))
        allow(Utils::GemSetup).to receive(:install_bundler_gems!)
        expect(Sandbox).to receive(:run_or_fork).with(any_args, source, "--force",
                                                      hash_including(step: "testing foo"))

        described_class.new(["--force", name]).run
      end
    end
  end

  context "with a core namesake and a HEAD install from another tap", :no_api, :trust_store do
    before do
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
    end

    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"alice" }

    it "resolves the installed tap and HEAD spec without evaluating the recipe in the parent" do
      tap = Tap.fetch("alice", "tools")
      source = <<~RUBY
        class Foo < Formula
          url "https://brew.sh/foo-1.0.tgz"
          head "https://brew.sh/foo.git", branch: "main"
        end
      RUBY
      write_test_file(CoreTap.instance.new_formula_path("foo"), source)
      write_test_file(tap.path/"Formula/foo.rb", source)
      Homebrew::Trust.trust!(:tap, tap)
      write_test_file(HOMEBREW_CELLAR/"foo/HEAD-abcdef0"/AbstractTab::FILENAME,
                      { source: { tap: tap.name, spec: "head" } }.to_json)
      expect(cmd).to receive(:test_formula).with(have_attributes(tap:, active_spec_sym: :head))

      cmd.run
    end
  end

  it "refuses to test an uninstalled formula" do
    foo = test_formula
    allow(foo).to receive(:latest_version_installed?).and_return(false)

    expect { cmd.test_formula(foo) }.to output(/Testing requires the latest version of foo/).to_stderr
  end

  it "refuses to test a formula that defines no test" do
    foo = formula("foo", url: "https://brew.sh/foo-1.0.tar.gz")
    allow(foo).to receive(:latest_version_installed?).and_return(true)

    expect { cmd.test_formula(foo) }.to output(/foo defines no test/).to_stderr
  end

  it "refuses to test an unlinked formula" do
    foo = test_formula
    allow(foo).to receive_messages(latest_version_installed?: true, linked?: false)

    expect { cmd.test_formula(foo) }.to output(/foo is not linked/).to_stderr
  end

  context "with an installed and linked formula" do
    sig { returns(Sandbox) }
    let(:sandbox) { instance_double(Sandbox).as_null_object }

    sig { params(offline: T::Boolean).returns(Formula) }
    def installed_formula(offline: false)
      foo = test_formula(offline:)
      allow(foo).to receive_messages(latest_version_installed?: true, linked?: true, recursive_dependencies: [])
      foo
    end

    before do
      ENV.delete("HOMEBREW_FORMULA_TEST_NETWORK")
      ENV.delete("RUST_BACKTRACE")
      download_queue = instance_double(Homebrew::DownloadQueue, fetch: nil, shutdown: nil, failed_downloads: [])
      allow(Homebrew::DownloadQueue).to receive(:new).and_return(download_queue)
      allow(Sandbox).to receive(:run_or_fork).and_yield(sandbox)
    end

    it "retries a failed source download before continuing to the next formula", :aggregate_failures do
      retry_cmd = described_class.new(["--retry", "foo", "bar"])
      foo = installed_formula
      allow(foo).to receive(:loaded_from_api?).and_return(true)
      allow(bar).to receive_messages(latest_version_installed?: true, linked?: true, test_defined?: true)
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(retry_cmd.args.named).to receive(:to_resolved_formulae).and_return([foo, bar])
      expect(Homebrew::API::Formula).to receive(:source_download_formula).with(foo).twice.and_raise("bad checksum")

      expect { retry_cmd.run }.to output(/Testing bar/).to_stdout.and output(/bad checksum/).to_stderr
      expect(Homebrew).to have_failed
    end

    it "shares one retry between the source download and the test", :aggregate_failures do
      api_formula = installed_formula
      allow(api_formula).to receive(:loaded_from_api?).and_return(true)
      allow(Homebrew::API::Formula).to receive(:source_download_formula)
        .and_invoke(->(_) { raise "bad checksum" }, ->(_) { installed_formula })
      expect(Sandbox).to receive(:run_or_fork).once.and_raise("test failed")

      expect { described_class.new(["--retry", "foo"]).test_formula(api_formula) }
        .to output(/test failed/).to_stderr
    end

    it "denies the test read access to the home directory" do
      expect(sandbox).to receive(:deny_read_home)

      cmd.test_formula(installed_formula)
    end

    it "allows the test to use sockets under its test path", :aggregate_failures do
      expect(sandbox).to receive(:allow_network) do |path:, type:|
        expect([path.to_s, type]).to eq([ENV.fetch("HOMEBREW_TEST_PATH"), :subpath])
      end

      cmd.test_formula(installed_formula)
    end

    it "does not deny network access by default" do
      expect(sandbox).not_to receive(:deny_all_network)

      cmd.test_formula(installed_formula)
    end

    it "denies network access to a formula that denies it for tests" do
      expect(sandbox).to receive(:deny_all_network)

      cmd.test_formula(installed_formula(offline: true))
    end

    it "retains the test directory of a failed test when debugging" do
      allow(Sandbox).to receive(:run_or_fork).and_raise("test failed")

      expect { described_class.new(["--debug", "foo"]).test_formula(installed_formula) }
        .to output(%r{Temporary files retained at:\n.*/foo-test-}).to_stdout
    end

    it "retries a failed test once with full Rust backtraces when passed --retry", :aggregate_failures do
      rust_backtraces = T.let([], T::Array[String])
      allow(Sandbox).to receive(:run_or_fork) do
        rust_backtraces << ENV.fetch("RUST_BACKTRACE", "unset")
        raise "test failed" if rust_backtraces == ["unset"]
      end

      expect { described_class.new(["--retry", "foo"]).test_formula(installed_formula) }
        .to output(/Testing foo \(again\)/).to_stdout
      expect(rust_backtraces).to eq(["unset", "full"])
      expect(Homebrew).not_to have_failed
    end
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

  it "does not load build-only dependencies to test an installed formula" do
    foo = test_formula
    dependency = Dependency.new("cmake", [:build])
    allow(foo).to receive_messages(latest_version_installed?: true, linked?: true, deps: [dependency])
    allow(Sandbox).to receive(:run_or_fork)
    expect(dependency).not_to receive(:installed?)

    cmd.test_formula(foo)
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
    test_each(%w[macos linux]) do |platform|
      it "blocks network access on #{platform}", needs_linux: platform == "linux", needs_macos: platform == "macos" do
        skip "Sandbox not available." unless Sandbox.available?
        skip "Nested sandboxing is not supported." if Sandbox.nested_sandbox?

        formula_name = "testball_offline_test"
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

        expect { brew "test", "--verbose", formula_name, "HOMEBREW_NO_INSTALL_FROM_API" => "1" }
          .to output(/curl: \((?:6\) Could not resolve host:|7\) Failed to connect to) example\.org/).to_stdout
          .and be_a_failure
      end
    end
  end
end
