# typed: true
# frozen_string_literal: true

require "test_bot"
require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::Formulae do
  describe "#run!" do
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
    end

    def run_formulae(*args, name: "foo")
      formulae.testing_formulae = [name]
      workdir.cd { formulae.run!(args: Homebrew::Cmd::TestBotCmd.new(args).args) }
    end

    def stub_cached_artifacts(artifacts)
      allow(formulae).to receive(:download_artifacts_from_previous_run!) do
        artifacts.each { |name, contents| write_test_file(workdir/"artifact-cache"/name, contents) }
      end
    end

    context "when running commands" do
      let(:dry_run) { false }
      let(:bottles) { %w[json tar.gz].map { |ext| "foo--1.0.#{Utils::Bottles.tag}.bottle.#{ext}" } }

      def stub_brew(failing:)
        allow(SystemCommand).to receive(:run).and_call_original
        allow(SystemCommand).to receive(:run).with("brew", any_args) do |_, args:, **|
          bottling = args.first(3) == %w[bottle --verbose --json]
          bottles.each { |name| write_test_file(workdir/name, "{}") } if bottling
          instance_double(SystemCommand::Result, success?:      args != failing,
                                                 merged_output: bottling ? "./#{bottles.last}" : "")
        end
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
    end

    it "records linkage output even for formulae without tests" do
      run_formulae("--dry-run")

      expect(formulae.steps.map(&:command)).to include(%w[brew linkage --cached foo])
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

      it "does not build a bottle" do
        dependency = formula("dependency", url: "dependency-1.0")
        stub_formula_loader dependency
        allow(dependency.bottle_specification).to receive(:tag?).and_return(false)
        allow(dependency.bottle_specification).to receive(:tag?)
          .with(Utils::Bottles.tag, no_older_versions: false)
          .and_return(true)

        expect { run_formulae("--dry-run") }.to output(/Not building a bottle for foo/).to_stderr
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
        "bar"         => [{ "not-runtime" => :build }, "existing", "baz"],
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

    it "does not write a warning annotation when platform bottles can become an all bottle" do
      write_bottle_json(tap_path, alternative_tag(tag), sha256)
      old_formula = all_bottle_formula(formula_path)

      expect { formulae.annotate_missing_all_bottle(old_formula, bottle_dir: tap_path) }
        .not_to output.to_stdout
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
