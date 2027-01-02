# typed: true
# frozen_string_literal: true

require "test_bot"
require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::Formulae do
  describe "#run!" do
    sig { returns(Homebrew::TestBot::Formulae) }
    subject(:formulae) do
      described_class.new(
        tap:, git: "git", dry_run:, fail_fast: false, verbose: false,
        output_paths: {
          bottle:                     HOMEBREW_TEMP/"bottle.txt",
          linkage:                    HOMEBREW_TEMP/"linkage.txt",
          skipped_or_failed_formulae: HOMEBREW_TEMP/"skipped.txt",
        }
      )
    end

    let(:tap) { nil }
    let(:dry_run) { true }
    let(:foo) { formula("foo", url: "https://brew.sh/foo-1.0.tar.gz") }
    # `run!` looks for bottles in the current directory.
    let(:workdir) { mktmpdir }

    before do
      ENV.delete("GITHUB_ACTIONS")
      allow(formulae).to receive(:previous_run_artifact_specifier).and_return("macos")
      stub_formula_loader foo
      allow(GitHub::API).to receive(:credentials_type).and_return(:none)
      allow(Utils).to receive(:popen_read).and_call_original
      # `run!` checks the exit status of `brew deps`.
      allow(Utils).to receive(:popen_read).with("brew", any_args) { Utils.popen_read("true") }
      allow(Utils).to receive(:safe_popen_read).and_call_original
      allow(Utils).to receive(:safe_popen_read).with("brew", any_args).and_return("")
      # A real `brew` subprocess would install into this checkout.
      stub_brew unless dry_run
    end

    def run_formulae(*args, name: "foo", testing: [name])
      formulae.testing_formulae = testing
      workdir.cd { formulae.run!(args: Homebrew::Cmd::TestBotCmd.new(args).args) }
    end

    def stub_cached_artifacts(artifacts)
      allow(formulae).to receive(:download_artifacts_from_previous_run!) do
        artifacts.each { |name, contents| write_test_file(workdir/"artifact-cache"/name, contents) }
      end
    end

    def bottles = %w[json tar.gz].map { |ext| "foo--1.0.#{Utils::Bottles.tag}.bottle.#{ext}" }

    def stub_brew(failing: nil, outputs: {}, stderr: {}, bottle_json: "{}")
      allow(SystemCommand).to receive(:run).and_call_original
      allow(SystemCommand).to receive(:run).with("brew", any_args) do |_, args:, **|
        bottling = args.first(3) == %w[bottle --verbose --json]
        if bottling
          write_test_file(workdir/bottles.first, bottle_json)
          write_test_file(workdir/bottles.last, "{}")
        end
        output = bottling ? "./#{bottles.last}" : outputs.fetch(args.first, "")
        # `Step#run` changes the encoding of the output in place.
        instance_double(SystemCommand::Result, success?: args != failing, stdout: output.dup,
                                               merged_output: "#{stderr[args.first]}#{output}")
      end
    end

    # `run!` writes the skipped and failed formulae to `GITHUB_OUTPUT`.
    def enable_github_actions
      ENV["GITHUB_ACTIONS"] = "true"
      ENV["GITHUB_OUTPUT"] = (workdir/"github_output").to_s
    end

    def passed_command = instance_double(SystemCommand::Result, success?: true, merged_output: +"", stdout: "")

    context "when running commands" do
      let(:dry_run) { false }
      let(:sandbox) { Sandbox.new }

      sig {
        params(
          cellar: String, digest: String, failing: T.nilable(String), dependency_poured: T.nilable(T::Boolean),
          relocated: T::Boolean, shared_cellar: T::Boolean
        ).returns([String, T::Array[T::Array[T.any(String, Pathname)]]])
      }
      def stub_shorter_prefix(cellar: Utils::Bottles.tag.default_cellar, digest: Digest::SHA256.hexdigest("{}"),
                              failing: nil, dependency_poured: true, relocated: true, shared_cellar: false)
        tab = { "runtime_dependencies" => [{ "full_name" => "bar", "pkg_version" => "1.0" }] }
        tags = { Utils::Bottles.tag.to_s => { "sha256" => digest, "tab" => tab } }
        metadata = JSON.generate("foo" => { "bottle" => { "cellar" => cellar, "tags" => tags } })
        stub_brew(bottle_json: metadata)
        allow(foo).to receive(:test_defined?).and_return(true)
        parent = mktmpdir.realpath
        stub_const("Homebrew::TestBot::ShorterPrefix::PARENT", parent)
        stub_const("Homebrew::DEFAULT_PREFIX", "#{parent}/longer")
        allow(Sandbox).to receive_messages(available?: true, nested_sandbox?: false)
        allow(Sandbox).to receive(:new).and_return(sandbox)
        commands = []
        allow(sandbox).to receive(:capture) do |brew, args:, **|
          prefix = brew.dirname.parent
          commands << args
          if args.first == failing
            next instance_double(SystemCommand::Result, success?: false, merged_output: "failed #{args.first}")
          end

          expect(sandbox.denied_read_paths).to include(HOMEBREW_PREFIX.realpath.to_s, HOMEBREW_CELLAR.realpath.to_s)
          expect(prefix.realpath.to_s.bytesize).to eq(Homebrew::DEFAULT_PREFIX.bytesize - 1)
          case args.first
          when "--prefix" then instance_double(SystemCommand::Result, success?: true, stdout: prefix.to_s)
          when "--cellar"
            cellar_path = prefix/"Cellar"
            cellar_path = HOMEBREW_CELLAR if shared_cellar
            instance_double(SystemCommand::Result, success?: true, stdout: cellar_path.to_s)
          when "install"
            repo = brew.realpath.dirname.parent.to_s
            writes = sandbox.profile.rules.filter_map do |rule|
              rule.filter&.type if rule.allow && rule.operation == "file-write*" && rule.filter&.path == repo
            end
            expect(writes.uniq).to eq(Sandbox.full_write_isolation? ? [:literal] : [])

            receipt = { "poured_from_bottle" => true }
            if relocated
              receipt["relocated_build_prefix"] = HOMEBREW_PREFIX.to_s
              receipt["relocated_files"] = []
            end
            write_test_file(prefix/"Cellar/foo/1.0/INSTALL_RECEIPT.json", JSON.generate(receipt))
            unless dependency_poured.nil?
              write_test_file(prefix/"Cellar/bar/1.0/INSTALL_RECEIPT.json",
                              JSON.generate(poured_from_bottle: dependency_poured))
            end
            passed_command
          else passed_command
          end
        end
        [metadata, commands]
      end

      sig { params(labels: T::Array[String]).void }
      def stub_core_pull_request(labels)
        ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-core"
        ENV["GITHUB_EVENT_NAME"] = "pull_request"
        allow(formulae).to receive(:github_event_payload).and_return({ "pull_request" => { "number" => 123 } })
        allow(GitHub).to receive(:pull_request_labels).with("Homebrew", "homebrew-core", 123).and_return(labels)
      end

      it "marks only the tested archive and keeps the updated JSON checksum", :aggregate_failures, :every_os do
        metadata, commands = stub_shorter_prefix
        run_formulae("--test-default-formula")

        expect(commands).to eq([["--prefix"], ["--cellar"], ["install", workdir/bottles.last],
                                %w[linkage --test], %w[test foo]])
        expected = JSON.parse(metadata)
        expected.fetch("foo").fetch("bottle")["cellar"] = "any_shorter"
        expect(JSON.parse((workdir/bottles.first).read)).to eq(expected)
        expect(workdir.cd { formulae.verify_local_bottles }).to be(true)
        expect(Homebrew::TestBot::ShorterPrefix::PARENT.children).to be_empty
      end

      it "installs test dependencies at the shorter prefix before running an offline test", :aggregate_failures do
        ENV["HOMEBREW_FORMULA_TEST_NETWORK"] = "deny"
        stub_formula_loader formula("test-only", url: "https://brew.sh/test-only-1.0.tar.gz")
        allow(foo).to receive(:deps).and_return([Dependency.new("test-only", [:test])])
        allow(formulae).to receive(:bottled?).and_return(true)
        _, commands = stub_shorter_prefix

        expect(sandbox).to receive(:deny_all_network).once.and_call_original
        run_formulae("--test-default-formula")

        expect(commands).to end_with(%w[install --formula --only-dependencies --include-test foo],
                                     %w[linkage --test], %w[test foo])
      end

      it "refuses to install into a shared Cellar", :aggregate_failures do
        metadata, commands = stub_shorter_prefix(shared_cellar: true)
        expect { run_formulae("--test-default-formula") }.to output(/unexpected Cellar/).to_stderr
        expect(commands).to eq([["--prefix"], ["--cellar"]])
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "retains the pin and continues the normal reinstall after a failed trial", :aggregate_failures do
        metadata, = stub_shorter_prefix(failing: "test")
        expect { run_formulae("--test-default-formula") }.to output(/failed test/).to_stderr
        expect((workdir/bottles.first).read).to eq(metadata)
        expect(formulae.failed_steps).to be_empty
        expect(Homebrew::TestBot::ShorterPrefix::PARENT.children).to be_empty
      end

      it "keeps the pin and skips the trial formula test after failed linkage", :aggregate_failures do
        metadata, commands = stub_shorter_prefix(failing: "linkage")
        expect { run_formulae("--test-default-formula") }.to output(/failed linkage/).to_stderr
        expect(commands.last).to eq(%w[linkage --test])
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "keeps the pin if a dependency was built from source", :aggregate_failures do
        metadata, = stub_shorter_prefix(dependency_poured: false)
        expect { run_formulae("--test-default-formula") }.to output(/bar/).to_stderr
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "keeps the pin if a recorded runtime dependency is missing", :aggregate_failures do
        metadata, = stub_shorter_prefix(dependency_poured: nil)
        expect { run_formulae("--test-default-formula") }.to output(/missing.*bar/).to_stderr
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "keeps the pin without a record of build-prefix relocation", :aggregate_failures do
        metadata, = stub_shorter_prefix(relocated: false)
        expect { run_formulae("--test-default-formula") }.to output(/relocation/).to_stderr
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "does not test or mark a mismatched archive", :aggregate_failures do
        metadata, commands = stub_shorter_prefix(digest: "0" * 64)
        expect { run_formulae("--test-default-formula") }.to output(/checksum/).to_stderr
        expect(commands).to be_empty
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "keeps the pin when the build prefix cannot be hidden", :aggregate_failures do
        metadata, commands = stub_shorter_prefix
        allow(Sandbox).to receive(:available?).and_return(false)
        expect { run_formulae("--test-default-formula") }.to output(/sandbox unavailable/).to_stderr
        expect(commands).to be_empty
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "skips verification for unrestricted bottles", :aggregate_failures do
        metadata, commands = stub_shorter_prefix(cellar: "any")
        run_formulae("--test-default-formula")
        expect(commands).to be_empty
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "skips the extra pour outside a publishing job" do
        ENV.delete("GITHUB_REPOSITORY")
        _, commands = stub_shorter_prefix
        run_formulae
        expect(commands).to be_empty
      end

      test_each(%w[CI-no-bottles CI-syntax-only CI-published-bottle-commits]) do |label|
        it "keeps the usual reinstall but skips the extra pour with #{label}" do
          stub_core_pull_request([label])
          metadata, commands = stub_shorter_prefix
          run_formulae
          aggregate_failures do
            expect(commands).to be_empty
            expect((workdir/bottles.first).read).to eq(metadata)
            expect(formulae.steps.map(&:command)).to include(["brew", "install", "./#{bottles.last}"])
          end
        end
      end

      it "verifies a publishable core bottle without changing its Cellar", :aggregate_failures do
        stub_core_pull_request(["CI-no-bottle-cache"])
        metadata, commands = stub_shorter_prefix
        expect { run_formulae }.to output(/Verified :any_shorter for foo/).to_stdout
        expect(commands).to end_with(%w[test foo])
        expect((workdir/bottles.first).read).to eq(metadata)
      end

      it "logs a failed shorter-prefix trial without annotating the core pull request" do
        enable_github_actions
        ENV.delete("HOMEBREW_TESTS")
        allow(formulae).to receive(:annotate_added_dependencies)
        stub_core_pull_request([])
        stub_shorter_prefix(failing: "linkage")

        expect { run_formulae }.to output(
          "Warning: Could not verify :any_shorter for foo: brew linkage --test failed\nfailed linkage\n",
        ).to_stderr.and output(/^::stop-commands::/).to_stdout
      end

      it "keeps the pin when the current labels cannot be read", :aggregate_failures do
        stub_core_pull_request([])
        allow(GitHub).to receive(:pull_request_labels).and_raise(GitHub::API::Error, "API unavailable")
        _, commands = stub_shorter_prefix
        expect { run_formulae }.to output(/API unavailable/).to_stderr
        expect(commands).to be_empty
      end

      it "skips the extra pour for pushes" do
        ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-core"
        ENV["GITHUB_EVENT_NAME"] = "push"
        _, commands = stub_shorter_prefix
        run_formulae
        expect(commands).to be_empty
      end

      test_each(%w[false true]) do |upload|
        it "respects upload=#{upload} for manual bottle builds" do
          ENV["GITHUB_REPOSITORY"] = "Homebrew/homebrew-core"
          ENV["GITHUB_EVENT_NAME"] = "workflow_dispatch"
          allow(formulae).to receive(:github_event_payload).and_return({ "inputs" => { "upload" => upload } })
          _, commands = stub_shorter_prefix
          run_formulae
          expect(commands.include?(%w[test foo])).to be(upload == "true")
        end
      end

      it "keeps the Library containing brew.sh readable but protected from writes", :aggregate_failures, :every_os do
        stub_shorter_prefix
        run_formulae("--test-default-formula")

        paths = [HOMEBREW_PREFIX, HOMEBREW_LIBRARY].map { |path| path.realpath.to_s }
        rules = sandbox.profile.rules.select { |rule| paths.include?(rule.filter&.path) }.group_by(&:operation)
        library = have_attributes(path: paths.last, type: :subpath)
        expect(rules.fetch("file-read*").last).to have_attributes(allow: true, filter: library)
        expect(rules.fetch("file-write*")).to all(have_attributes(allow: false, filter: library))
      end

      it "lets Portable Ruby resolve both prefix directories without reading their contents", :needs_macos do
        stub_shorter_prefix
        stub_const("HOMEBREW_PREFIX", Pathname(Homebrew::DEFAULT_PREFIX)/".brew-padded-arm64")
        HOMEBREW_PREFIX.mkpath
        run_formulae("--test-default-formula")

        paths = [HOMEBREW_PREFIX.realpath.to_s, Homebrew::DEFAULT_PREFIX]
        rules = sandbox.profile.rules.select { |rule| paths.include?(rule.filter&.path) }
        expect(rules.map { |r| [r.filter&.path, r.allow, r.operation, r.filter&.type] }.uniq).to eq(
          paths.map { |path| [path, false, "file-read*", :subpath] } +
          paths.map { |path| [path, true, "file-read-metadata", :literal] },
        )
      end

      it "skips the trial without retrying a failed setup and continues the reinstall", :aggregate_failures do
        ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"
        metadata, commands = stub_shorter_prefix
        Homebrew::TestBot::ShorterPrefix::PARENT.rmdir

        expect { run_formulae("--test-default-formula") }.not_to output.to_stderr
        expect(commands).to be_empty
        expect((workdir/bottles.first).read).to eq(metadata)
        expect(formulae.steps.map(&:command)).to include(["brew", "install", "./#{bottles.last}"])
      end

      # `run!` deletes bottles without a checksum and fails if a bottle with one is missing.
      it "keeps the checksums of bottles moved from the artifact cache", :aggregate_failures do
        stub_brew(failing: %w[install --verbose --formula --build-bottle foo])
        allow(formulae).to receive(:artifact_cache_valid?).and_return(true)
        stub_cached_artifacts(bottles.to_h { |name| [name, "{}"] })
        run_formulae

        expect(workdir.children.map { it.basename.to_s }).to match_array(bottles)
        expect(formulae.failed_steps).to be_empty
      end

      it "keeps the checksums of bottles moved after a linkage failure", :aggregate_failures do
        stub_brew(failing: %w[linkage --test foo])
        run_formulae

        expect((workdir/"failed").children.map { it.basename.to_s }).to match_array(bottles)
        expect(formulae.failed_steps).to be_empty
      end

      it "reports ignored failures as skipped" do
        stub_brew(failing: %w[install --verbose --formula --build-bottle foo])

        expect { run_formulae }
          .to output(/SKIPPED.*foo/).to_stdout.and output(/install failed/).to_stderr
      end

      it "fails and deletes a bottle that changed after it was built", :aggregate_failures do
        run_formulae
        (workdir/bottles.last).write "changed"

        expect { expect(workdir.cd { formulae.verify_local_bottles }).to be(false) }
          .to output(/Bottle checksum mismatch for .*#{Regexp.escape(bottles.last)}!/).to_stderr
        expect(workdir/bottles.last).not_to exist
        expect(formulae.failed_steps.map(&:command)).to eq([["false"]])
      end

      it "fails when a bottle that it built is missing", :aggregate_failures do
        run_formulae
        (workdir/bottles.first).unlink

        expect { expect(workdir.cd { formulae.verify_local_bottles }).to be(false) }
          .to output(/Missing bottle JSON: .*#{Regexp.escape(bottles.first)}/).to_stderr
        expect(formulae.failed_steps.map(&:command)).to eq([["false"]])
      end

      it "deletes bottles that it did not build", :aggregate_failures do
        unexpected_bottle = write_test_file(workdir/"bar--1.0.#{Utils::Bottles.tag}.bottle.tar.gz", "")

        expect { expect(workdir.cd { formulae.verify_local_bottles }).to be(false) }
          .to output(/Unexpected bottle tarball: .*bar--1\.0/).to_stderr
        expect(unexpected_bottle).not_to exist
      end
    end

    it "reports progress when testing at least three formulae" do
      %w[bar baz].each { |name| stub_formula_loader formula(name, url: "https://brew.sh/#{name}-1.0.tar.gz") }

      expect { run_formulae("--dry-run", testing: %w[foo bar baz]) }
        .to output(/Test progress: 1 formula\(e\) tested, 2 remaining/).to_stdout
    end

    it "checks which formulae used a deleted formula" do
      formulae.deleted_formulae = ["deleted"]
      run_formulae("--dry-run", testing: [])

      expect(formulae.steps.map(&:command))
        .to eq([%w[brew uses --formula --include-build --include-optional --include-test deleted]])
    end

    it "records skipped formulae for later GitHub Actions steps", :aggregate_failures do
      enable_github_actions
      allow(foo).to receive(:disabled?).and_return(true)
      run_formulae("--dry-run")

      expect((workdir/"github_output").read).to eq("skipped_or_failed_formulae=foo\n")
      expect((HOMEBREW_TEMP/"skipped.txt").read).to eq("foo")
    end

    it "uninstalls bash after testing it in GitHub Actions" do
      enable_github_actions
      stub_formula_loader formula("bash", url: "https://brew.sh/bash-1.0.tar.gz")
      formulae.added_formulae = ["bash"]
      run_formulae("--dry-run", name: "bash")

      expect(formulae.steps.last&.command).to eq(%w[brew uninstall --formula --force bash])
    end

    it "installs CA certificates when they must come from Homebrew" do
      ENV["HOMEBREW_FORCE_BREWED_CA_CERTIFICATES"] = "1"
      run_formulae("--dry-run")

      expect(formulae.steps.map(&:command)).to include(%w[brew install --formulae ca-certificates])
    end

    it "records linkage output even for formulae without tests" do
      run_formulae("--dry-run")

      expect(formulae.steps.map(&:command)).to include(%w[brew linkage foo])
    end

    context "with a head spec that downloads with Homebrew curl" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          head "https://brew.sh/foo.tar.gz", using: :homebrew_curl
        end
      end

      it "installs curl" do
        run_formulae("--dry-run")

        expect(formulae.steps.map(&:command)).to include(%w[brew install curl])
      end
    end

    it "does not install curl for a formula without a head spec" do
      run_formulae("--dry-run")

      expect(formulae.steps.map(&:command)).not_to include(%w[brew install curl])
    end

    context "with an older compatible bottle for a dependency" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "dependency"
        end
      end

      before do
        dependency = formula("dependency", url: "dependency-1.0")
        stub_formula_loader dependency
        allow(dependency.bottle_specification).to receive(:tag?).and_return(false)
        allow(dependency.bottle_specification).to receive(:tag?)
          .with(Utils::Bottles.tag, no_older_versions: false)
          .and_return(true)
      end

      it "does not build a bottle" do
        expect { run_formulae("--dry-run") }.to output(/Not building a bottle for foo/).to_stderr
      end

      it "annotates the formula instead in GitHub Actions" do
        enable_github_actions
        formulae.added_formulae = ["foo"]

        expect { run_formulae("--dry-run") }.to output(
          /^::warning file=\S+foo\.rb,title=No bottle built for foo::foo has unbottled dependencies, so a bottle/,
        ).to_stdout
      end
    end

    shared_context "with a build dependency" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "dependency" => :build
        end
      end
      let(:dependency) do
        formula("dependency") do
          T.bind(self, T.class_of(Formula))
          url "dependency-1.0"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end
      end

      before do
        stub_formula_loader dependency
        allow(Utils).to receive(:safe_popen_read)
          .with("brew", "deps", "--formula", "--include-build", "--include-test", "--full-name", "foo")
          .and_return("dependency\n")
      end
    end

    context "with a build dependency" do
      include_context "with a build dependency"

      it "skips the formula when the dependency has no compatible bottle" do
        allow(dependency.bottle_specification).to receive(:tag?).and_return(false)

        expect { run_formulae("--dry-run") }
          .to output(/foo has dependencies without compatible bottles:\n\s+dependency/).to_stderr
      end

      it "links the dependency when it is installed but not linked" do
        allow(Utils).to receive(:safe_popen_read).with("brew", "list", "--formula", "--full-name")
                                                 .and_return("dependency\n")
        run_formulae("--dry-run")

        expect(formulae.steps.map(&:command)).to include(%w[brew link dependency])
      end

      it "installs the dependency from source when it is also being tested" do
        run_formulae("--dry-run", testing: %w[dependency foo])

        expect(formulae.steps.map(&:command)).to include(
          %w[brew fetch --formulae --retry --build-from-source dependency],
          %w[brew install --formulae --build-from-source dependency],
          %w[brew postinstall dependency],
        )
      end
    end

    context "when bottling a formula with a build dependency" do
      include_context "with a build dependency"

      let(:dry_run) { false }

      it "uninstalls the build dependency before installing the bottle", :every_os do
        run_formulae

        expect(formulae.steps.map(&:command).each_cons(2)).to include([
          %w[brew uninstall --formulae --force --ignore-dependencies dependency],
          %W[brew install --only-dependencies ./#{bottles.last}],
        ])
      end
    end

    context "with a versioned dependency", :no_api do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "openssl@3"
        end
      end

      before do
        stub_formula_loader(formula("openssl@3") do
          T.bind(self, T.class_of(Formula))
          url "openssl-3.0"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end)
      end

      it "unlinks the unversioned formula so the dependency is used" do
        openssl = formula("openssl", url: "openssl-1.0")
        stub_formula_loader openssl
        (openssl.prefix/"bin").mkpath
        (HOMEBREW_LINKED_KEGS/"openssl").mkpath
        run_formulae("--dry-run")

        expect(formulae.steps.map(&:command)).to include(%w[brew unlink openssl])
      end

      it "still installs the formula when there is no unversioned formula" do
        allow(Formulary).to receive(:loader_for).with("openssl", any_args)
                                                .and_raise(FormulaUnavailableError.new("openssl"))
        run_formulae("--dry-run")

        expect(formulae.steps.map(&:command)).to include(%w[brew install --verbose --formula --build-bottle foo])
      end
    end

    context "with a tap other than Homebrew/core" do
      let(:tap) { Tap.fetch("homebrew", "foo") }

      it "bottles the formula for a GitHub release in the tap" do
        root_url = "https://github.com/Homebrew/homebrew-foo/releases/download/foo-1.0"
        run_formulae("--dry-run")

        expect(formulae.steps.map(&:command)).to include(%W[brew bottle --verbose --json foo --root-url=#{root_url}])
      end
    end

    context "with a test block" do
      let(:dry_run) { false }
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          test { true }
        end
      end

      it "runs the test" do
        run_formulae

        expect(formulae.steps.map(&:command)).to include(%w[brew test --verbose foo])
      end

      it "reports a failing test and sets the bottles aside", :aggregate_failures do
        stub_brew(failing: %w[test --verbose foo])

        expect { run_formulae }.to output(/test failed/).to_stderr
        expect((workdir/"failed").children.map { it.basename.to_s }).to match_array(bottles)
      end
    end

    context "with a livecheck block" do
      let(:dry_run) { false }
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          livecheck { url "https://brew.sh/foo" }
        end
      end

      def livecheck_command = %w[brew livecheck --autobump --formula --json --full-name foo]

      def run_with_livecheck_result(result)
        stub_brew(outputs: { "livecheck" => JSON.generate([result]) })
        run_formulae
      end

      it "checks the formula version with livecheck" do
        run_formulae

        expect(formulae.steps.map(&:command)).to include(livecheck_command)
      end

      it "parses livecheck JSON when brew also warns on stderr" do
        json = JSON.generate([{ "status" => "error", "messages" => ["No versions"] }])
        stub_brew(outputs: { "livecheck" => json }, stderr: { "livecheck" => "::warning::The image is deprecated\n" })

        expect { run_formulae }.to output(/Error: No versions/).to_stderr
      end

      it "reports the messages of a livecheck error" do
        expect { run_with_livecheck_result("status" => "error", "messages" => ["No versions", "Timed out"]) }
          .to output(/Error: No versions\nTimed out\n/).to_stderr
      end

      it "reports a livecheck error without messages" do
        expect { run_with_livecheck_result("status" => "error") }
          .to output(/Error: Error encountered \(no message provided\)/).to_stderr
      end

      it "annotates a livecheck error in GitHub Actions" do
        enable_github_actions
        formulae.added_formulae = ["foo"]

        expect { run_with_livecheck_result("status" => "error", "messages" => ["No versions"]) }
          .to output(/^::error file=\S+foo\.rb,title=foo%3A livecheck error::No versions$/).to_stdout
      end

      it "warns when the formula version is newer than the livecheck version" do
        version = { "current" => "1.0", "latest" => "0.9", "newer_than_upstream" => true }

        expect { run_with_livecheck_result("version" => version) }.to output(
          /Warning: The formula version \(1\.0\) is newer than the version from `brew livecheck` \(0\.9\)\./,
        ).to_stderr
      end

      it "warns without versions when livecheck does not report them" do
        expect { run_with_livecheck_result("version" => { "newer_than_upstream" => true }) }
          .to output(/Warning: The formula version is newer than the version from `brew livecheck`\./).to_stderr
      end

      it "annotates a formula version newer than the livecheck version in GitHub Actions" do
        enable_github_actions
        formulae.added_formulae = ["foo"]

        expect { run_with_livecheck_result("version" => { "newer_than_upstream" => true }) }.to output(
          /^::warning file=\S+foo\.rb,title=foo%3A Formula version newer than livecheck::The formula version is/,
        ).to_stdout
      end

      it "does not warn when the formula version matches the livecheck version" do
        version = { "current" => "1.0", "latest" => "1.0", "newer_than_upstream" => false }

        expect { run_with_livecheck_result("version" => version) }.not_to output(/livecheck/).to_stderr
      end

      it "reports stderr and continues with the remaining checks when livecheck fails", :aggregate_failures do
        stub_brew(failing: livecheck_command.drop(1), stderr: { "livecheck" => "livecheck failed" })
        run_formulae

        expect(formulae.failed_steps.map(&:output)).to include("livecheck failed")
        expect(formulae.steps.map(&:command)).to include(%w[brew style --formula foo])
      end
    end

    context "with a skipped livecheck block" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          livecheck { skip "No version information available" }
        end
      end

      it "does not check the formula version with livecheck" do
        run_formulae("--dry-run")

        expect(formulae.steps.map { it.command[1] }).not_to include("livecheck")
      end
    end

    context "when a local patch has changed since the cached bottle was built" do
      let(:tap) { instance_double(Tap, path: repository, core_tap?: true) }
      let(:repository) { mktmpdir }
      let(:foo) do
        formula("foo", path: write_test_file(repository/"foo.rb", "formula\n")) do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          patch { file "patches/foo.diff" }
        end
      end

      before do
        patch_path = write_test_file(repository/"patches/foo.diff", "old patch\n")
        system "git", "-C", repository.to_s, "init", "--quiet"
        system "git", "-C", repository.to_s, "add", "."
        system "git", "-C", repository.to_s, "commit", "--quiet", "-m", "initial"
        revision = Utils.safe_popen_read("git", "-C", repository, "rev-parse", "HEAD").chomp
        patch_path.write "new patch\n"
        stub_cached_artifacts("foo--1.0.#{Utils::Bottles.tag}.bottle.json" =>
          JSON.generate("foo" => { "formula" => { "tap_git_revision" => revision } }))
      end

      it "builds the formula instead of using the bottle" do
        run_formulae("--dry-run")

        expect(formulae.steps.map(&:command)).to include(%w[brew install --verbose --formula --build-bottle foo])
      end
    end

    context "when the formula has not changed since the cached bottle was built" do
      let(:dry_run) { false }
      let(:tap) { instance_double(Tap, path: repository, core_tap?: true) }
      let(:repository) { mktmpdir }
      let(:foo) do
        formula("foo", path: write_test_file(repository/"foo.rb", "formula\n")) do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
        end
      end

      before do
        system "git", "-C", repository.to_s, "init", "--quiet"
        system "git", "-C", repository.to_s, "add", "."
        system "git", "-C", repository.to_s, "commit", "--quiet", "-m", "initial"
        revision = Utils.safe_popen_read("git", "-C", repository, "rev-parse", "HEAD").chomp
        bottle_json = JSON.generate("foo" => { "formula" => { "tap_git_revision" => revision } })
        stub_cached_artifacts(%w[json tar.gz].to_h do |extension|
          ["foo--1.0.#{Utils::Bottles.tag}.bottle.#{extension}", bottle_json]
        end)
        # `brew` would install into this checkout and no remote has the revision of the bottle to fetch.
        allow(SystemCommand).to receive(:run)
          .and_return(instance_double(SystemCommand::Result, success?: true, merged_output: ""))
      end

      it "names the commit that built the bottle without its diff" do
        expect { run_formulae }
          .to output(/^Bottle for foo built at \h+ \(initial, \d{4}-\d{2}-\d{2}\)\n(?!\ndiff --git)/).to_stdout
      end
    end

    context "when a formula with a build dependency has not changed since its cached bottle was built" do
      let(:dry_run) { false }
      let(:tap) { instance_double(Tap, path: repository, core_tap?: true) }
      let(:repository) { mktmpdir }
      let(:foo) do
        formula("foo", path: write_test_file(repository/"foo.rb", "formula\n")) do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "dependency" => :build
        end
      end

      def cache_bottles(names)
        revision = Utils.safe_popen_read("git", "-C", repository, "rev-parse", "HEAD").chomp
        bottle_json = JSON.generate(
          "foo" => { "formula" => { "tap_git_revision" => revision, "tap_git_path" => "foo.rb" } },
        )
        stub_cached_artifacts(names.to_h { |name| [name, name.end_with?(".json") ? bottle_json : "bottle"] })
      end

      before do
        # Its formula is outside the repository, so comparing it with the revision of the bottle would fail.
        stub_formula_loader(formula("dependency") do
          T.bind(self, T.class_of(Formula))
          url "dependency-1.0"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end)
        system "git", "-C", repository.to_s, "init", "--quiet"
        system "git", "-C", repository.to_s, "add", "."
        system "git", "-C", repository.to_s, "commit", "--quiet", "-m", "initial"
        cache_bottles(bottles)
        # The repository has no remote to fetch the revision of the bottle from.
        allow(SystemCommand).to receive(:run).with("git", hash_including(args: array_including("fetch")))
                                             .and_return(passed_command)
      end

      it "installs the bottle from the cache whatever its build dependencies" do
        run_formulae

        expect(formulae.steps.map(&:command)).to include(%W[brew install artifact-cache/#{bottles.last}])
      end

      it "names the commit that built the cached bottle" do
        expect { run_formulae }
          .to output(/^==> Bottle cache hit\nBottle for foo built at \h+ \(initial, \d{4}-\d{2}-\d{2}\)$/).to_stdout
      end

      it "announces the cached bottle as a notice in GitHub Actions" do
        enable_github_actions
        formulae.added_formulae = ["foo"]

        expect { run_formulae }
          .to output(/^::notice file=foo\.rb,title=Bottle cache hit::Bottle for foo built at \h+ \(initial/).to_stdout
      end

      it "builds the formula when the cache has no bottle tarball for it" do
        cache_bottles(bottles.first(1))
        run_formulae

        expect(formulae.steps.map(&:command)).to include(%w[brew install --verbose --formula --build-bottle foo])
      end
    end

    context "with a build dependency on Git" do
      let(:dry_run) { false }
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "git" => :build
          test { true }
        end
      end

      before do
        # Keeps the real Git formula from being loaded.
        stub_formula_loader(formula("git") do
          T.bind(self, T.class_of(Formula))
          url "git-1.0"
          bottle { sha256 cellar: :any_skip_relocation, Utils::Bottles.tag.to_sym => TEST_SHA256 }
        end)
      end

      def expect_brew(args, env:)
        expect(SystemCommand).to receive(:run).with("brew", hash_including(args:, env:)).and_return(passed_command)
      end

      it "lets the build use the Git dependency" do
        expect_brew(%w[install --verbose --formula --build-bottle foo],
                    env: { "HOMEBREW_GIT_PATH" => nil, "HOMEBREW_DEVELOPER" => nil })
        run_formulae
      end

      it "keeps the build-only Git dependency from the test" do
        expect_brew(%w[test --verbose foo], env: {})
        run_formulae
      end
    end

    context "for the bottle build" do
      before do
        allow(formulae).to receive_messages(bottled?: true, build_bottle?: true, cleanup?: false,
                                            unsatisfied_requirements_messages: "Unavailable requirement")
        allow(formulae).to receive(:annotate_added_dependencies)
        allow(formulae).to receive(:install_ca_certificates_if_needed)
        allow(formulae).to receive(:skipped)

        run_formulae("--except=homepage", "--skip-revision-audit")
        formulae.added_formulae = ["foo"]
        run_formulae("--skip-online-checks")
      end

      it "fetches test resources and respects offline and online audit options" do
        expect(formulae.steps.map(&:command)).to include(%w[brew audit --formula foo --strict],
                                                         %w[brew fetch --formula --retry foo --test --build-bottle],
                                                         %w[brew audit --formula foo --online --git --skip-style
                                                            --except=homepage,revision])
      end
    end

    context "when cleaning up dependencies" do
      let(:foo) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/foo-1.0.tar.gz"
          depends_on "build" => :build
          depends_on "runtime"
          depends_on "test" => :test
        end
      end

      before do
        %w[build runtime test transitive].each do |name|
          stub_formula_loader formula(name) {
            T.bind(self, T.class_of(Formula))
            url "https://brew.sh/#{name}-1.0.tar.gz"
            depends_on "transitive" if name == "runtime"
          }
        end
        allow(formulae).to receive_messages(bottled?: true, build_bottle?: true, cleanup?: false,
                                            artifact_cache_valid?: false)
        allow(formulae).to receive(:annotate_added_dependencies)
        allow(formulae).to receive(:install_ca_certificates_if_needed)
        allow(formulae).to receive(:bottle_reinstall_formula) { (foo.prefix/"bin").mkpath }
        allow(Utils).to receive(:safe_popen_read)
          .with("brew", "deps", "--formula", "--include-build", "--include-test", "--full-name", "foo")
          .and_return("build\nruntime\ntest\ntransitive\n")
        allow(Utils).to receive(:safe_popen_read)
          .with("brew", "deps", "--formula", "--include-test", "foo")
          .and_return("runtime\ntest\ntransitive\n")
      end

      it "keeps direct and transitive runtime dependencies of the installed formula" do
        run_formulae

        expect(formulae.steps.last&.command)
          .to eq(%w[brew uninstall --formulae --force --ignore-dependencies build test])
      end

      it "removes all temporary dependencies when the formula is not installed" do
        allow(formulae).to receive(:bottle_reinstall_formula)

        run_formulae

        expect(formulae.steps.last&.command)
          .to eq(%w[brew uninstall --formulae --force --ignore-dependencies build runtime test transitive])
      end

      it "does not resolve runtime dependencies when there is nothing to remove" do
        (foo.prefix/"bin").mkpath
        allow(foo).to receive(:disabled?).and_return(true)

        expect(foo).not_to receive(:runtime_formula_dependencies)

        run_formulae
      end
    end

    context "with Portable Ruby" do
      let(:tap) { CoreTap.instance }

      it "keeps verifying the attestations of the bottles it installs" do
        allow(Formula).to receive(:[]).with("portable-ruby").and_return(instance_double(Formula))
        allow(Dependency).to receive(:expand).and_return([])
        ENV["HOMEBREW_NO_VERIFY_ATTESTATIONS"] = nil

        run_formulae("--dry-run", name: "portable-ruby")

        expect(ENV.fetch("HOMEBREW_NO_VERIFY_ATTESTATIONS", nil)).to be_nil
      end

      it "installs glibc from a bottle and builds bottles for its other dependencies" do
        stub_formula_loader(formula("portable-ruby", url: "https://brew.sh/portable-ruby-4.0.1.tar.gz") do
          T.bind(self, T.class_of(Formula))
          depends_on "glibc@2.17" => :build
          depends_on "portable-zlib" => :build
          depends_on "test-only" => :test
        end)
        stub_formula_loader formula("portable-zlib", url: "https://brew.sh/portable-zlib-1.3.tar.gz")

        run_formulae("--dry-run", name: "portable-ruby")

        expect(formulae.steps.map(&:command))
          .to include(%w[brew install glibc@2.17], %w[brew install --build-bottle portable-zlib])
      end
    end

    context "when validating a Portable Ruby bottle" do
      let(:tap) { CoreTap.instance }
      let(:dry_run) { false }
      let(:library) { mktmpdir }

      before do
        stub_const("HOMEBREW_LIBRARY_PATH", library)
        # macOS only validates a bottle that differs from the running Portable Ruby.
        write_test_file(library/"vendor/portable-ruby-version", "3.4.8\n")
        stub_formula_loader formula("portable-ruby", url: "https://brew.sh/portable-ruby-4.0.1.tar.gz")
        allow(Utils::Bottles).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:arm64_sonoma))
        allow(Utils::PortableRuby).to receive(:sync_bundler_version!).with("4.0.1_1").and_return("4.0.3")
        allow(OS).to receive(:not_tier_one_configuration?).and_return(false)
      end

      def portable_ruby_bottle(tag = "arm64_sonoma.bottle")
        write_test_file(workdir/"portable-ruby--4.0.1_1.#{tag}.tar.gz", "bottle")
      end

      def validate_portable_ruby = run_formulae(name: "portable-ruby")

      it "points the vendored Portable Ruby at the built bottle", :aggregate_failures, :every_os do
        bottle = portable_ruby_bottle
        validate_portable_ruby

        expect((library/"vendor/portable-ruby-version").read).to eq("4.0.1_1\n")
        expect((library/".ruby-version").read).to eq("4.0.1\n")
        expect((library/"vendor/portable-ruby-arm64-darwin").read)
          .to eq("ruby_TAG=arm64_sonoma\nruby_SHA=#{bottle.sha256}\n")
        expect((HOMEBREW_CACHE/"portable-ruby-4.0.1_1.arm64_sonoma.bottle.tar.gz").read).to eq("bottle")
      end

      it "names the platform file after the architecture and OS of a Linux bottle" do
        allow(Utils::Bottles).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:x86_64_linux))
        bottle = portable_ruby_bottle("x86_64_linux.bottle")
        validate_portable_ruby

        expect((library/"vendor/portable-ruby-x86_64-linux").read)
          .to eq("ruby_TAG=x86_64_linux\nruby_SHA=#{bottle.sha256}\n")
      end

      it "runs the checks that gate a Homebrew/brew pull request with the new Portable Ruby" do
        portable_ruby_bottle
        validate_portable_ruby

        expect(formulae.steps.map(&:command).last(11)).to eq [
          %w[brew vendor-install ruby],
          %w[brew vendor-gems --no-commit --update=--ruby,--bundler=4.0.3],
          %w[brew typecheck --update],
          %w[brew style],
          %w[brew typecheck],
          %w[brew install-bundler-gems --groups=all],
          %w[brew tests --online --coverage],
          %w[brew update-test],
          %w[brew update-test --to-tag],
          %w[brew update-test --commit=HEAD],
          %w[brew test-bot --only-formulae --only-json-tab --test-default-formula],
        ]
      end

      it "skips the style check and most tests on configurations that are not tier one", :aggregate_failures do
        allow(OS).to receive(:not_tier_one_configuration?).and_return(true)
        portable_ruby_bottle
        validate_portable_ruby

        expect(formulae.steps.map(&:command)).to include(%w[brew tests --online --coverage --only=cask,formula])
        expect(formulae.steps.map(&:command)).not_to include(%w[brew style])
      end

      it "fails when no bottle was built" do
        expect { validate_portable_ruby }
          .to output(/no bottle file found for portable-ruby validation/).to_stderr
      end

      it "fails when the bottle filename has no bottle tag" do
        portable_ruby_bottle("arm64_sonoma.bottle.partial")

        expect { validate_portable_ruby }.to output(
          /could not parse bottle filename portable-ruby--4\.0\.1_1\.arm64_sonoma\.bottle\.partial\.tar\.gz/,
        ).to_stderr
      end

      it "fails when the bottle filename has no version" do
        write_test_file(workdir/"portable-ruby--.arm64_sonoma.bottle.tar.gz", "bottle")

        expect { validate_portable_ruby }.to output(
          /could not parse portable-ruby version from portable-ruby--\.arm64_sonoma\.bottle\.tar\.gz/,
        ).to_stderr
      end
    end
  end

  describe "#dependency_name_match?" do
    it "requires exact matches when either name is tap-qualified", :aggregate_failures do
      Dir.mktmpdir do |tmpdir|
        output_paths = {
          bottle:                     Pathname.new("#{tmpdir}/bottle.txt"),
          linkage:                    Pathname.new("#{tmpdir}/linkage.txt"),
          skipped_or_failed_formulae: Pathname.new("#{tmpdir}/skipped.txt"),
        }
        formulae = described_class.new(
          tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false,
          output_paths:
        )

        expect(formulae.dependency_name_match?(Dependency.new("foo"), "foo")).to be(true)
        expect(formulae.dependency_name_match?(Dependency.new("homebrew/core/foo"), "homebrew/core/foo"))
          .to be(true)
        expect(formulae.dependency_name_match?(Dependency.new("homebrew/core/foo"), "foo")).to be(false)
        expect(formulae.dependency_name_match?(Dependency.new("homebrew/core/foo"), "user/tap/foo"))
          .to be(false)
      end
    end
  end

  describe "#install_padded_prefix_source_dependencies" do
    let!(:formulae) do
      tmpdir = mktmpdir.to_s
      described_class.new(
        tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false,
        output_paths: {
          bottle:                     Pathname.new("#{tmpdir}/bottle.txt"),
          linkage:                    Pathname.new("#{tmpdir}/linkage.txt"),
          skipped_or_failed_formulae: Pathname.new("#{tmpdir}/skipped.txt"),
        }
      )
    end

    before do
      compatible = instance_double(Formula, bottle: instance_double(Bottle))
      incompatible = instance_double(Formula, bottle: nil)
      allow(Formulary).to receive(:factory).with("compatible").and_return(compatible)
      allow(Formulary).to receive(:factory).with("incompatible").and_return(incompatible)
      allow(Utils::Bottles).to receive(:tag).and_return(Utils::Bottles::Tag.from_symbol(:arm64_tahoe))
    end

    it "installs dependencies without compatible bottles at a padded prefix" do
      stub_const("HOMEBREW_PREFIX", Pathname(Homebrew::MACOS_ARM64_BOTTLE_PREFIX))

      formulae.install_padded_prefix_source_dependencies(%w[compatible incompatible])

      expect(formulae.steps.map(&:command)).to eq [
        %w[brew install --formulae --build-from-source incompatible],
      ]
    end
  end

  shared_context "with dependency changes to annotate" do
    subject(:formulae) do
      described_class.new(
        tap: impact_tap, git: "git", dry_run: true, fail_fast: false, verbose: false,
        output_paths: {
          bottle:                     Pathname("bottle.txt"),
          linkage:                    Pathname("linkage.txt"),
          skipped_or_failed_formulae: Pathname("skipped.txt"),
        }
      )
    end

    let(:impact_tap) { CoreTap.instance }
    let(:repository) { impact_tap.path }

    before do
      ENV["GITHUB_ACTIONS"] = "true"
      allow(formulae).to receive(:opoo) { |message| raise message }
      allow(Utils).to receive(:safe_popen_read)
        .with("git", "-C", repository, "diff", "--no-ext-diff", "--no-renames", "--name-only", "--diff-filter=MD",
              "-z", "origin/HEAD", "HEAD").and_return("Formula/foo.rb\0")
    end
  end

  describe "#annotate_added_dependencies" do
    include_context "with dependency changes to annotate"

    let(:packages) do
      {
        "foo"         => ["existing", "bar", "baz"],
        "existing"    => [],
        "bar"         => [{ "not-runtime" => :build }, { "other" => :test }, "existing", "baz"],
        "baz"         => [{ "not-runtime" => :test }, { "recommended" => :recommended }],
        "recommended" => [{ "not-runtime" => :optional }],
        "not-runtime" => ["other"],
        "other"       => [],
      }.to_h do |name, dependencies|
        package = formula(name, url: "#{name}-1.0") do
          T.bind(self, T.class_of(Formula))
          dependencies.each { |dependency| depends_on dependency }
        end
        [name, package]
      end
    end

    context "for the new recursive dependency impact" do
      let!(:test_formula) { packages.fetch("foo") }

      before do
        packages.except("foo").each_value { |package| stub_formula_loader package }
        { "bar" => 1_000_000, "baz" => 500_000, "recommended" => 400_000 }.each do |name, size|
          allow(packages.fetch(name)).to receive(:bottle_for_tag)
            .and_return(instance_double(Bottle, fetch_tab: nil, installed_size: size))
        end
        allow(Utils).to receive(:safe_popen_read)
          .with("git", "-C", repository, "diff", "--no-ext-diff", "--unified=0",
                "origin/HEAD", "HEAD", "--", test_formula.path.relative_path_from(repository).to_s).and_return <<~DIFF
                  @@ -2,0 +7,2 @@
                  +  depends_on "bar"
                  +  depends_on "baz"
                DIFF
        allow(Utils).to receive(:safe_popen_read)
          .with("git", "-C", repository, "show",
                "origin/HEAD:#{test_formula.path.relative_path_from(repository)}").and_return <<~RUBY
                  class Foo < Formula
                    url "foo-1.0"
                    depends_on "existing"
                  end
                RUBY
      end

      it "writes a warning annotation" do
        expect { formulae.annotate_added_dependencies(test_formula) }.to output(<<~EOS).to_stdout
          ::warning file=#{test_formula.path.relative_path_from(repository)},line=7,\
          title=foo%3A dependency impact::Recursive runtime dependencies on #{Utils::Bottles.tag}: \
          3 added, 0 removed (net change: 3). Installed size change: +1.9MB. \
          Added: `bar`, `baz`, `recommended`.
        EOS
      end

      it "annotates the line of a dependency added in place of a line starting with `--`" do
        allow(Utils).to receive(:safe_popen_read)
          .with("git", "-C", repository, "diff", "--no-ext-diff", "--unified=0",
                "origin/HEAD", "HEAD", "--", test_formula.path.relative_path_from(repository).to_s).and_return <<~DIFF
                  @@ -7 +7,2 @@
                  --- a/Makefile
                  +  depends_on "bar"
                  +  depends_on "baz"
                DIFF

        expect { formulae.annotate_added_dependencies(test_formula) }
          .to output(/\A::warning file=[^,]+,line=7,/).to_stdout
      end

      it "counts the unchanged lines that Git shows between added lines" do
        allow(Utils).to receive(:safe_popen_read)
          .with("git", "-C", repository, "diff", "--no-ext-diff", "--unified=0",
                "origin/HEAD", "HEAD", "--", test_formula.path.relative_path_from(repository).to_s).and_return <<~DIFF
                  @@ -2,2 +7,4 @@
                  +  license "MIT"
                     url "foo-1.0"
                     depends_on "existing"
                  +  depends_on "bar"
                DIFF

        expect { formulae.annotate_added_dependencies(test_formula) }.to output(/,line=10,/).to_stdout
      end
    end

    it "warns when the dependency impact cannot be determined" do
      allow(formulae).to receive(:opoo).and_call_original
      allow(Utils).to receive(:safe_popen_read)
        .with("git", "-C", repository, "diff", "--no-ext-diff", "--unified=0", any_args)
        .and_raise(ErrorDuringExecution.new(["git", "diff"], status: 128))

      expect { formulae.annotate_added_dependencies(packages.fetch("foo")) }.to output(
        /Failed to determine dependency impact for foo: Failure while executing; `git diff` exited with 128/,
      ).to_stderr
    end
  end

  describe "#run! without an `extend/os` implementation", :needs_generic_os do
    it "cannot name the artifacts of a previous run" do
      formulae = described_class.new(
        tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false,
        output_paths: {
          bottle:                     HOMEBREW_TEMP/"bottle.txt",
          linkage:                    HOMEBREW_TEMP/"linkage.txt",
          skipped_or_failed_formulae: HOMEBREW_TEMP/"skipped.txt",
        }
      )
      args = Homebrew::Cmd::TestBotCmd.new(["--dry-run"]).args

      expect { mktmpdir.cd { formulae.run!(args:) } }
        .to raise_error(NotImplementedError, %r{Formulae must implement previous_run_artifact_specifier in extend/os})
        .and output(/Running Formulae#run!/).to_stdout
    end
  end

  describe "#annotate_added_dependencies with a real tap history", :no_api do
    include_context "with dependency changes to annotate"

    let(:git) do
      ["git", "-C", repository.to_s, "-c", "user.name=Test", "-c", "user.email=test@example.test",
       "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null"]
    end

    sig { params(name: String, dependencies: T::Array[String]).void }
    def write_impact_formula(name, dependencies)
      path = repository/"Formula/#{name}.rb"
      path.dirname.mkpath
      depends_on_lines = dependencies.map { |dependency| "depends_on #{dependency.inspect}" }.join("\n  ")
      path.write <<~RUBY
        class #{Formulary.class_s(name)} < Formula
          url "https://example.com/#{name}-1.0.tar.gz"
          #{depends_on_lines}
        end
      RUBY
    end

    sig { void }
    def commit_impact_formulae
      Utils.safe_popen_read(*git, "add", ".")
      Utils.safe_popen_read(*git, "commit", "--quiet", "-m", "Update formulae")
    end

    before do
      allow(Utils).to receive(:safe_popen_read).and_call_original
      write_impact_formula("foo", %w[libssh2 openssl@3])
      write_impact_formula("libssh2", %w[openssl@3])
      write_impact_formula("openssl@3", %w[ca-certificates])
      write_impact_formula("openssl@4", %w[ca-certificates])
      write_impact_formula("ca-certificates", [])
      Utils.safe_popen_read(*git, "init", "--quiet")
      Utils.safe_popen_read(*git, "remote", "add", "origin", impact_tap.default_remote)
      commit_impact_formulae
      Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/HEAD", "HEAD")
      allow(Formulary).to receive(:factory).and_wrap_original do |method, *args, **kwargs|
        loaded = method.call(*args, **kwargs)
        size = { "openssl@3" => 23_000_000, "openssl@4" => 24_000_000, "newlib" => nil }.fetch(loaded.name, 0)
        allow(loaded).to receive(:bottle_for_tag)
          .and_return(instance_double(Bottle, fetch_tab: nil, installed_size: size))
        loaded
      end
    end

    it "compares dependencies when an unchanged core dependency uses computed metadata" do
      ca = repository/"Formula/ca-certificates.rb"
      ca.write(ca.read.sub("  url", "  desc ENV.fetch('LANG', 'Certificates')\n  url"))
      commit_impact_formulae
      Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/HEAD", "HEAD")
      write_impact_formula("foo", %w[libssh2 openssl@4])
      commit_impact_formulae

      expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }
        .to output(/dependency impact.*Added: `openssl@4`/).to_stdout
    end

    it "compares JSONC dependencies with the previous Ruby recipe" do
      (repository/"Formula/foo.rb").unlink
      write_test_file(repository/"Formula/foo.jsonc", <<~JSON)
        {
          "version": "1.0", "url": "https://example.com/foo-1.0.tar.gz", "sha256": "#{"a" * 64}",
          "depends_on": { "libssh2": "runtime", "openssl@4": "runtime" },
          "install": ["configure", "make install"],
        }
      JSON
      commit_impact_formulae
      ENV["HOMEBREW_DISABLE_LOAD_FORMULA"] = "1"

      expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }
        .to output(%r{file=Formula/foo.jsonc,.*dependency impact.*Added: `openssl@4`}).to_stdout
    end

    it "uses the previous dependencies of formulae migrated in the same change" do
      write_impact_formula("foo", %w[libssh2 openssl@4])
      write_impact_formula("libssh2", %w[openssl@4])
      commit_impact_formulae
      warning = [
        "::warning file=Formula/foo.rb,line=4,",
        "title=foo%3A dependency impact::Recursive runtime dependencies on #{Utils::Bottles.tag}: ",
        "1 added, 1 removed (net change: 0). Installed size change: +1MB. ",
        "Added: `openssl@4`. Removed: `openssl@3`.\n",
      ].join
      expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }.to output(warning).to_stdout
    end

    it "traverses a deleted previous dependency and its descendants" do
      write_impact_formula("foo", %w[openssl@4])
      (repository/"Formula/libssh2.rb").unlink
      commit_impact_formulae
      warning = [
        "::warning file=Formula/foo.rb,line=3,",
        "title=foo%3A dependency impact::Recursive runtime dependencies on #{Utils::Bottles.tag}: ",
        "1 added, 2 removed (net change: -1). Installed size change: unknown (1 unknown size). ",
        "Added: `openssl@4`. Removed: `libssh2`, `openssl@3`.\n",
      ].join
      expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }.to output(warning).to_stdout
    end

    it "reports a lower bound when only added dependency sizes are unknown" do
      write_impact_formula("newlib", [])
      write_impact_formula("foo", %w[libssh2 openssl@3 openssl@4 newlib])
      commit_impact_formulae

      expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }
        .to output(/Installed size change: at least \+24MB \(1 unknown size\)\./).to_stdout
    end

    it "annotates the line of a dependency added after a line without a trailing newline" do
      formula_path = repository/"Formula/foo.rb"
      formula_path.write(formula_path.read.chomp)
      commit_impact_formulae
      Utils.safe_popen_read(*git, "update-ref", "refs/remotes/origin/HEAD", "HEAD")
      write_impact_formula("foo", %w[libssh2 openssl@3 openssl@4])
      commit_impact_formulae

      expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }
        .to output(%r{\A::warning file=Formula/foo\.rb,line=5,}).to_stdout
    end

    context "with explicitly enabled optional dependencies" do
      before do
        write_impact_formula("newlib", [])
        (repository/"Formula/foo.rb").write <<~RUBY
          class Foo < Formula
            url "https://example.com/foo-1.0.tar.gz"
            depends_on "libssh2" => "with-newlib"
          end
        RUBY
        (repository/"Formula/libssh2.rb").write <<~RUBY
          class Libssh2 < Formula
            url "https://example.com/libssh2-1.0.tar.gz"
            depends_on "openssl@3"
            depends_on "newlib" => :optional
          end
        RUBY
        commit_impact_formulae
      end

      it "includes transitive dependencies" do
        expect { formulae.annotate_added_dependencies(Formulary.factory("foo")) }
          .to output(/1 added, 0 removed \(net change: 1\).*Added: `newlib`\./).to_stdout
      end
    end

    context "with multiple annotations" do
      before do
        write_impact_formula("foo", %w[libssh2 openssl@4])
        write_impact_formula("libssh2", %w[openssl@4])
        commit_impact_formulae
        allow(formulae).to receive(:puts)
      end

      it "loads each historical formula only once" do
        expect(Utils)
          .to receive(:safe_popen_read).with("git", "-C", repository, "show", "origin/HEAD:Formula/libssh2.rb")
          .once
                                       .and_call_original

        2.times { formulae.annotate_added_dependencies(Formulary.factory("foo")) }
      end
    end

    shared_context "with a non-core tap" do
      let(:impact_tap) { Tap.fetch("homebrew/test-bot") }
    end

    context "with a non-core tap" do
      include_context "with a non-core tap"

      before do
        write_impact_formula("foo", %w[openssl@4])
        (repository/"Formula/libssh2.rb").unlink
        commit_impact_formulae
      end

      it "finds a deleted dependency declared without its tap prefix" do
        warning = [
          "::warning file=Formula/foo.rb,line=3,",
          "title=foo%3A dependency impact::",
          "Recursive runtime dependencies on #{Utils::Bottles.tag}: ",
          "1 added, 2 removed (net change: -1). Installed size change: unknown (1 unknown size). ",
          "Added: `homebrew/test-bot/openssl@4`. ",
          "Removed: `homebrew/test-bot/libssh2`, `homebrew/test-bot/openssl@3`.\n",
        ].join
        expect do
          formulae.annotate_added_dependencies(Formulary.factory("#{impact_tap}/foo"))
        end.to output(warning).to_stdout
      end
    end

    context "with a non-core tap and the same name" do
      include_context "with a non-core tap"

      before do
        (CoreTap.instance.path/"Formula/libssh2.rb").write <<~RUBY
          class Libssh2 < Formula
            url "https://example.com/libssh2-1.0.tar.gz"
          end
        RUBY
        write_impact_formula("foo", %w[openssl@4])
        (repository/"Formula/libssh2.rb").unlink
      end

      it "preserves core precedence over a deleted non-core formula" do
        commit_impact_formulae

        expect { formulae.annotate_added_dependencies(Formulary.factory("#{impact_tap}/foo")) }
          .to output(%r{Removed: `homebrew/test-bot/openssl@3`, `libssh2`\.}).to_stdout
      end
    end
  end

  describe "#annotate_added_dependencies when replacing a versioned dependency" do
    include_context "with dependency changes to annotate"

    let(:current) do
      formula("foo") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "openssl@4"
      end
    end
    let(:old_dependency) { "openssl@3" }
    let(:old_size) { 23_000_000 }
    let(:new_size) { 24_000_000 }

    before do
      certificates = formula("ca-certificates", url: "certificates-1.0")
      stub_formula_loader certificates
      { "openssl@3" => old_size, "openssl@4" => new_size }.each do |name, size|
        openssl = formula(name) do
          T.bind(self, T.class_of(Formula))
          url "openssl-1.0"
          depends_on "ca-certificates"
        end
        stub_formula_loader openssl
        allow(openssl).to receive(:bottle_for_tag)
          .and_return(instance_double(Bottle, fetch_tab: nil, installed_size: size))
      end
      allow(Utils).to receive(:safe_popen_read)
        .with("git", "-C", repository, "diff", "--no-ext-diff", "--unified=0",
              "origin/HEAD", "HEAD", "--", current.path.relative_path_from(repository).to_s)
        .and_return <<~DIFF
          @@ -3 +3 @@
          -  depends_on "#{old_dependency}"
          +  depends_on "openssl@4"
        DIFF
      allow(Utils).to receive(:safe_popen_read)
        .with("git", "-C", repository, "show",
              "origin/HEAD:#{current.path.relative_path_from(repository)}").and_return <<~RUBY
                class Foo < Formula
                  url "foo-1.0"
                  depends_on "#{old_dependency}"
                end
              RUBY
    end

    it "reports the replacement and net size without counting shared dependencies" do
      warning = [
        "::warning file=#{current.path.relative_path_from(repository)},line=3,",
        "title=foo%3A dependency impact::Recursive runtime dependencies on #{Utils::Bottles.tag}: ",
        "1 added, 1 removed (net change: 0). Installed size change: +1MB. ",
        "Added: `openssl@4`. Removed: `openssl@3`.\n",
      ].join
      expect { formulae.annotate_added_dependencies(current) }.to output(warning).to_stdout
    end

    context "when the replacement is smaller" do
      let(:new_size) { 22_000_000 }

      it "reports the size reduction" do
        expect { formulae.annotate_added_dependencies(current) }
          .to output(/Installed size change: -1MB\./).to_stdout
      end
    end

    context "when a bottle size is unavailable" do
      let(:old_size) { nil }

      it "does not present a partial size difference as the net change" do
        expect { formulae.annotate_added_dependencies(current) }
          .to output(/Installed size change: unknown \(1 unknown size\)\./).to_stdout
      end
    end

    context "when the declaration is only moved" do
      let(:old_dependency) { "openssl@4" }

      it "does not annotate an unchanged dependency set" do
        expect { formulae.annotate_added_dependencies(current) }.not_to output.to_stdout
      end
    end

    context "when another new dependency still needs the old version" do
      let(:current) do
        formula("foo") do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          depends_on "openssl@4"
          depends_on "consumer"
        end
      end

      before do
        consumer = formula("consumer") do
          T.bind(self, T.class_of(Formula))
          url "consumer-1.0"
          depends_on "openssl@3"
        end
        stub_formula_loader consumer
        allow(consumer).to receive(:bottle_for_tag)
          .and_return(instance_double(Bottle, fetch_tab: nil, installed_size: 500_000))
        allow(Utils).to receive(:safe_popen_read)
          .with("git", "-C", repository, "diff", "--no-ext-diff", "--unified=0",
                "origin/HEAD", "HEAD", "--", current.path.relative_path_from(repository).to_s)
          .and_return <<~DIFF
            @@ -3 +3,2 @@
            -  depends_on "openssl@3"
            +  depends_on "openssl@4"
            +  depends_on "consumer"
          DIFF
      end

      it "reports the combined growth without subtracting the retained dependency" do
        warning = [
          "::warning file=#{current.path.relative_path_from(repository)},line=3,",
          "title=foo%3A dependency impact::Recursive runtime dependencies on #{Utils::Bottles.tag}: ",
          "2 added, 0 removed (net change: 2). Installed size change: +24.5MB. ",
          "Added: `consumer`, `openssl@4`.\n",
        ].join
        expect { formulae.annotate_added_dependencies(current) }.to output(warning).to_stdout
      end
    end
  end

  describe "#annotate_missing_all_bottle" do
    sig { params(tag: Utils::Bottles::Tag).returns(String) }
    def alternative_tag(tag)
      return "tahoe" if tag.to_s == "arm64_tahoe"

      "arm64_tahoe"
    end

    sig { params(formula_path: Pathname, tag: Utils::Bottles::Tag, sha256: String).void }
    def write_platform_bottle_formula(formula_path, tag, sha256)
      formula_path.dirname.mkpath
      formula_path.write <<~RUBY
        class Foo < Formula
          desc "Foo"
          homepage "https://example.com"
          url "foo-1.0"
          sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

          bottle do
            sha256 cellar: :any_skip_relocation, #{tag.to_sym}: "#{sha256}"
          end
        end
      RUBY
    end

    sig {
      params(
        tap_path: Pathname,
        tag:      T.any(String, Utils::Bottles::Tag),
        sha256:   String,
        cellar:   String,
      ).void
    }
    def write_bottle_json(tap_path, tag, sha256, cellar: "any_skip_relocation")
      (tap_path/"foo--1.0.#{tag}.bottle.json").write JSON.generate(
        "foo" => {
          "bottle" => {
            "cellar" => cellar,
            "tags"   => {
              tag.to_s => {
                "sha256" => sha256,
              },
            },
          },
        },
      )
    end

    sig { params(formula_path: Pathname).returns(Formula) }
    def all_bottle_formula(formula_path)
      formula("foo", path: formula_path) do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        bottle do
          sha256 cellar: :any_skip_relocation,
                 all:    "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
        end
      end
    end

    let(:tap_path) { mktmpdir }
    let(:tag) { Utils::Bottles.tag }
    let(:sha256) { "b" * 64 }
    let(:formula_path) { tap_path/"Formula/foo.rb" }
    let(:formulae) do
      described_class.new(
        tap: instance_double(Tap, path: tap_path), git: "git", dry_run: true, fail_fast: false, verbose: false,
        output_paths: {
          bottle:                     tap_path/"bottle.txt",
          linkage:                    tap_path/"linkage.txt",
          skipped_or_failed_formulae: tap_path/"skipped.txt",
        }
      )
    end

    before do
      ENV["GITHUB_ACTIONS"] = "true"
      ENV["GITHUB_WORKSPACE"] = tap_path.to_s
      write_platform_bottle_formula(formula_path, tag, sha256)
      write_bottle_json(tap_path, tag, sha256)
    end

    it "checks the rewritten JSONC bottle without parsing it as Ruby" do
      path = write_test_file(formula_path.sub_ext(".jsonc"), <<~JSON)
        {
          // After the local bottle merge.
          "bottle": { "files": { "#{tag}": { "cellar": "any_skip_relocation", "sha256": "#{sha256}" } } },
        }
      JSON
      write_bottle_json(tap_path, alternative_tag(tag), "d" * 64)

      expect { formulae.annotate_missing_all_bottle(all_bottle_formula(path), bottle_dir: tap_path) }
        .to output(%r{file=Formula/foo.jsonc,.*missing %3Aall bottle}).to_stdout
    end

    it "does not warn when the merged JSON still has an all bottle" do
      path = write_test_file(formula_path.sub_ext(".jsonc"), { bottle: { files: { all: { sha256: } } } }.to_json)
      write_bottle_json(tap_path, alternative_tag(tag), "d" * 64)

      expect { formulae.annotate_missing_all_bottle(all_bottle_formula(path), bottle_dir: tap_path) }
        .to output("").to_stdout.and output("").to_stderr
    end

    it "writes a warning annotation for a platform-specific bottle replacing an all bottle" do
      write_bottle_json(tap_path, alternative_tag(tag), "d" * 64)
      old_formula = all_bottle_formula(formula_path)
      warning = [
        "::warning file=Formula/foo.rb,line=8,title=foo%3A missing %3Aall bottle::",
        "This formula had an `:all` bottle but the #{tag} test-bot bottle is platform-specific ",
        "(cellar `any_skip_relocation`, sha256 `#{sha256}`). ",
        "If the final bottle merge cannot create a new `:all` bottle, expect publishing without one anyway; ",
        "this is for information only and should not block merge.\n",
      ].join
      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }.to output(warning).to_stdout
    end

    it "does not write a warning annotation when local JSON already has an all bottle" do
      write_bottle_json(tap_path, "all", "e" * 64)
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }.not_to output.to_stdout
    end

    it "does not write a warning annotation for a single platform-specific bottle" do
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .not_to output.to_stdout
    end

    it "writes a warning annotation when matching checksums have different cellars" do
      write_bottle_json(tap_path, alternative_tag(tag), sha256, cellar: "any")
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .to output(/title=foo%3A missing %3Aall bottle::.*sha256 `#{sha256}`/).to_stdout
    end

    it "warns when identical shorter-prefix bottles still need platform tags" do
      write_bottle_json(tap_path, tag, sha256, cellar: "any_shorter")
      write_bottle_json(tap_path, alternative_tag(tag), sha256, cellar: "any_shorter")
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .to output(/title=foo%3A missing %3Aall bottle::.*sha256 `#{sha256}`/).to_stdout
    end

    it "does not write a warning annotation when platform bottles can become an all bottle" do
      write_bottle_json(tap_path, alternative_tag(tag), sha256)
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .not_to output.to_stdout
    end

    it "warns instead of annotating outside GitHub Actions" do
      ENV.delete("GITHUB_ACTIONS")
      write_bottle_json(tap_path, alternative_tag(tag), "d" * 64)
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .to output(/Warning: This formula had an `:all` bottle but the #{tag} test-bot bottle is platform-specific/)
        .to_stderr
    end

    it "omits the bottle details when there is no local bottle for this platform" do
      (tap_path/"foo--1.0.#{tag}.bottle.json").unlink
      other_tags = %w[arm64_tahoe tahoe arm64_sequoia] - [tag.to_s]
      write_bottle_json(tap_path, other_tags.fetch(0), "d" * 64)
      write_bottle_json(tap_path, other_tags.fetch(1), "e" * 64)
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .to output(/the #{tag} test-bot bottle is platform-specific\. If the final bottle merge/).to_stdout
    end

    it "warns when the local bottle JSON cannot be read" do
      (tap_path/"foo--1.0.#{tag}.bottle.json").write "not JSON"
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .to output(/Warning: Failed to determine missing `:all` bottle impact for foo: /).to_stderr
    end
  end

  describe "#testing_portable_ruby?" do
    it "returns false (not nil) when tap is nil" do
      # Regression test: without `!!`, tap&.core_tap? returns nil when tap is nil,
      # and `nil && ...` evaluates to nil, violating the T::Boolean return type.
      Dir.mktmpdir do |tmpdir|
        output_paths = {
          bottle:                     Pathname.new("#{tmpdir}/bottle.txt"),
          linkage:                    Pathname.new("#{tmpdir}/linkage.txt"),
          skipped_or_failed_formulae: Pathname.new("#{tmpdir}/skipped.txt"),
        }
        formulae = described_class.new(
          tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false,
          output_paths:
        )

        result = formulae.testing_portable_ruby?
        expect(result).to be(false)
      end
    end
  end

  describe "#verify_local_bottles" do
    it "returns false (not nil) when testing portable ruby" do
      # Regression test: the early return for portable ruby must be `return false`,
      # not bare `return` (which returns nil), to satisfy the T::Boolean return type.
      Dir.mktmpdir do |tmpdir|
        output_paths = {
          bottle:                     Pathname.new("#{tmpdir}/bottle.txt"),
          linkage:                    Pathname.new("#{tmpdir}/linkage.txt"),
          skipped_or_failed_formulae: Pathname.new("#{tmpdir}/skipped.txt"),
        }
        formulae = described_class.new(
          tap: CoreTap.instance, git: "git", dry_run: true, fail_fast: false, verbose: false,
          output_paths:
        )
        formulae.testing_formulae = ["portable-ruby"]

        result = formulae.verify_local_bottles
        expect(result).to be(false)
      end
    end
  end

  describe "#cleanup_bottle_etc_var" do
    let(:f) { formula("test-bot-config", path: Formulary.core_path("test-bot-config"), url: "foo-2.0") }

    let(:config_file) { HOMEBREW_PREFIX/"etc/test-bot-config.conf" }

    let(:default_config_file) { Pathname.new("#{config_file}.default") }

    before do
      tmpdir = mktmpdir
      f

      default_config_file
      FileUtils.rm_rf f.rack
      FileUtils.rm_f [config_file, default_config_file]

      write_test_file(f.rack/"1.0/.bottle/etc/test-bot-config.conf", "old\n")
      write_test_file(f.bottle_prefix/"etc/test-bot-config.conf", "new\n")
      write_test_file(config_file, "old\n")

      described_class.new(
        tap: nil, git: "git", dry_run: true, fail_fast: false, verbose: false,
        output_paths: {
          bottle:                     Pathname.new("#{tmpdir}/bottle.txt"),
          linkage:                    Pathname.new("#{tmpdir}/linkage.txt"),
          skipped_or_failed_formulae: Pathname.new("#{tmpdir}/skipped.txt"),
        }
      ).cleanup_bottle_etc_var(f)
    end

    it "restores bottled config with InstallRenamed handling" do
      expect([config_file.read, default_config_file.exist?]).to eq(["new\n", false])
    ensure
      FileUtils.rm_rf f.rack if f
      FileUtils.rm_f [config_file, default_config_file] if config_file && default_config_file
    end
  end
end
