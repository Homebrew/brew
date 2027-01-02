# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/bump-formula-pr"
require "utils/ast"
require "utils/pypi"

RSpec.describe Homebrew::DevCmd::BumpFormulaPr do
  sig { returns(Homebrew::DevCmd::BumpFormulaPr) }
  subject(:bump_formula_pr) { described_class.new(["test"]) }

  let(:f) do
    formula("test", url: "https://brew.sh/test-1.2.3.tgz")
  end

  def clear_formula_caches
    CoreTap.instance.clear_cache
    Formulary.clear_cache
    Formula.clear_cache
  end

  it_behaves_like "parseable arguments"

  context "with a local core repository" do
    let!(:formula_path) { setup_test_formula "testball" }

    let(:tarball) { TEST_FIXTURE_DIR/"tarballs/testball2-0.1.tbz" }

    let(:args) do
      ["--write-only", "--no-audit", "--version=0.2", "--url=file://#{tarball}", "--sha256=#{tarball.sha256}"]
    end

    before do
      CoreTap.instance.path.cd do
        system "git", "init"
        system "git", "remote", "add", "origin", "https://github.com/Homebrew/homebrew-core"
      end
    end

    it "updates a Formula without creating a pull request", :aggregate_failures, :integration_test do
      # Skip the autobump list check, which downloads the formula API.
      expect { brew "bump-formula-pr", *args, "testball", "HOMEBREW_TEST_BOT_AUTOBUMP" => "1" }.to be_a_success
      expect(formula_path.read).to include("version \"0.2\"")
    end
  end

  describe "#resource_checkboxes" do
    it "retains source annotations in the review checklist during a dry run" do
      command = described_class.new(["--dry-run", "test"])

      expect(command.resource_checkboxes(f, "# TODO: review this change", Version.new("1.2.4")))
        .to eq(["- [ ] TODO and FIXME comments have been checked."])
    end
  end

  describe "#github_release_notes" do
    def url = "https://github.com/example/project/archive/refs/tags/v1.2.4.tar.gz"

    it "redirects GitHub issue and pull request links in release notes" do
      search_url = "https://github.com/search?q=https://github.com/other/repo/issues/42&type=code"
      allow(GitHub::API).to receive(:open_rest).and_return(
        "body"     => <<~EOS,
          Fixes [a bug](https://github.com/example/project/issues/42#issuecomment-123)
          Merged in https://github.com/other/repo.js/pull/7
          https://github.com/example/project/compare/v1.2.3...v1.2.4
          #{search_url}
        EOS
        "html_url" => "https://github.com/example/project/releases/tag/v1.2.4",
      )

      expect(bump_formula_pr.github_release_notes(url, Set.new)).to include(<<~EOS)
        Fixes [a bug](https://redirect.github.com/example/project/issues/42#issuecomment-123)
        Merged in https://redirect.github.com/other/repo.js/pull/7
        https://github.com/example/project/compare/v1.2.3...v1.2.4
        #{search_url}
      EOS
    end

    it "escapes release links and records the release only once", :aggregate_failures do
      releases = Set.new
      allow(GitHub::API).to receive(:open_rest).and_return(
        "body" => "Release changes", "html_url" => 'https://example.com/?a=1&b="2"', "prerelease" => true,
      )

      expect(bump_formula_pr.github_release_notes(url, releases))
        .to include("prerelease notes", "Release changes", "?a=1&amp;b=&quot;2&quot;")
      expect(bump_formula_pr.github_release_notes(url, releases)).to eq("")
    end

    context "when the request is blocked by an IP allow list" do
      let(:allowlist_error) do
        GitHub::API::AuthenticationFailedError.new(
          :env_token,
          "Although you appear to have the correct authorization credentials, the `example` organization has " \
          "an IP allow list enabled, and your IP address is not permitted to access this resource.",
        )
      end

      def release_url = "#{GitHub::API_URL}/repos/example/project/releases/tags/v1.2.4"

      before { allow(GitHub::API).to receive(:open_rest).with(release_url).and_raise(allowlist_error) }

      it "retries without credentials" do
        release = { "body" => "Release changes", "html_url" => "https://example.com/release" }
        allow(GitHub::API).to receive(:open_rest).with(release_url, authenticated: false).and_return(release)

        expect(bump_formula_pr.github_release_notes(url, Set.new)).to include("Release changes")
      end

      it "raises when the retry fails" do
        allow(GitHub::API).to receive(:open_rest).with(release_url, authenticated: false)
                                                 .and_raise(GitHub::API::Error, "Server Error")

        expect { bump_formula_pr.github_release_notes(url, Set.new) }
          .to raise_error(GitHub::API::Error, "Server Error")
      end
    end

    it "raises other authentication errors" do
      allow(GitHub::API).to receive(:open_rest)
        .and_raise(GitHub::API::AuthenticationFailedError.new(:env_token, "Bad credentials"))

      expect { bump_formula_pr.github_release_notes(url, Set.new) }
        .to raise_error(GitHub::API::AuthenticationFailedError, /Bad credentials/)
    end
  end

  describe "#run when the formula has patches" do
    def formula_path = CoreTap.instance.new_formula_path("patchball")
    def patch_url = "https://github.com/example/project/commit/#{"a" * 40}.patch"
    def other_url = "https://github.com/example/project/commit/#{"d" * 40}.patch"
    subject(:command) do
      described_class.new([*options, "--no-audit", "--url=#{source_url}", "--sha256=#{"b" * 64}", "patchball"])
    end

    let(:patch_inclusion) { instance_double(GitHub::PatchInclusion) }
    let(:options) { ["--write-only"] }

    def source_url = "https://github.com/example/project/archive/v2.0.tar.gz"

    before do
      formula_path.dirname.mkpath
      formula_path.write <<~RUBY
        class Patchball < Formula
          url "https://github.com/example/project/archive/v1.0.tar.gz"
          sha256 "#{"a" * 64}"

          # Backport a build fix.
          patch do
            url "#{patch_url}"
            sha256 "#{"c" * 64}"
          end

          patch do
            url "#{other_url}"
            sha256 "#{"e" * 64}"
          end
        end
      RUBY
      formula = Formulary.from_contents("patchball", formula_path, formula_path.read)
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(CoreTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                  remote_repository: "Homebrew/homebrew-core")
      allow(command).to receive_messages(check_new_version: nil, check_pull_requests: nil,
                                         update_matching_version_resources!: {})
      allow(PyPI).to receive(:update_python_resources!)
      allow(command.args.named).to receive(:to_formulae).and_return([formula])
      allow(Formula).to receive(:[]).with("patchball").and_return(formula)
      allow(GitHub).to receive(:too_many_open_prs?).and_return(false)
      allow(GitHub::PatchInclusion).to receive(:new).and_return(patch_inclusion)
      allow(patch_inclusion).to receive(:removal_reason)
        .with(patch_url, source_url:, tag: nil, revision: nil)
        .and_return("Patch inclusion evidence.")
      allow(patch_inclusion).to receive(:removal_reason)
        .with(other_url, source_url:, tag: nil, revision: nil)
        .and_return(nil)
      allow(Homebrew::Bump).to receive(:create_pr)
    end

    it "writes the version bump, removes incorporated patches and retains unverified patches" do
      command.prepare_formula_bump("patchball", Formula["patchball"], CoreTap.instance,
                                   "Homebrew/homebrew-core", added_release_info: Set.new, patch_inclusion:)

      expect(formula_path.read)
        .to include(source_url, other_url)
        .and exclude(patch_url, "# Backport a build fix.", "\n\n\n")
    end

    context "when writing a pull request proposal" do
      let(:directory) { mktmpdir }
      let(:options) { ["--write-pr-to=#{directory}"] }

      it "exports the audited change and restores the checkout without publishing", :aggregate_failures do
        original = formula_path.read
        expect(Homebrew::Bump).not_to receive(:create_pr)
        allow(CoreTap.instance).to receive(:git_head).and_return("a" * 40)
        command.run
        proposal = JSON.parse((directory/"patchball.json").read)
        prepared = proposal.fetch("formulae").fetch("patchball")
        expect(prepared).to include(source_url)
        expect(Utils::AST::FormulaAST.valid_bump?(original, prepared,
                                                  version: proposal.fetch("version"))).to be(true)
        expect(formula_path.read).to eq(original)
      end
    end

    context "with a dry run" do
      let(:options) { ["--dry-run"] }

      it "reports the removal without changing the formula", :aggregate_failures do
        original = formula_path.read

        expect(Homebrew::Bump).to receive(:create_pr).with(
          have_attributes(pr_message: include("Patch inclusion evidence.", "`patch` blocks have been checked.")),
          dry_run: true, no_fork: false, fork_org: nil, commit: false,
        )

        expect { command.run }.to output(/Would remove patch/).to_stdout
        expect(formula_path.read).to eq(original)
      end
    end

    context "when audit fails" do
      let(:options) { [] }

      it "restores both the original version and its patch", :aggregate_failures do
        original = formula_path.read
        allow(command).to receive(:run_audit).and_return(true)

        expect { command.run }.to raise_error(SystemExit)
        expect(formula_path.read).to eq(original)
      end
    end
  end

  describe "#run when bumping synced formulae", :trust_store do
    subject(:command) do
      formula_names = formulae.map(&:full_name).join(",")
      described_class.new([
        *options, "--bump-synced=#{formula_names}",
        "--url=https://brew.sh/updated-2.0.tar.gz", "--sha256=#{"b" * 64}", formulae.first.full_name
      ])
    end

    def tap = CoreTap.instance

    def options = []

    let(:formulae) do
      %w[first second third].map do |name|
        path = tap.new_formula_path(name)
        path.dirname.mkpath
        path.write <<~RUBY
          class #{name.capitalize} < Formula
            url "https://brew.sh/#{name}-1.0.tar.gz"
            sha256 "#{"a" * 64}"
          end
        RUBY
        Formulary.from_contents(name, path, path.read, tap:)
      end
    end

    before do
      Homebrew::Trust.trust!(:tap, tap.name)
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(tap).to receive_messages(allow_bump?: true, git?: true, remote_repository: tap.full_name)
      allow(command).to receive_messages(check_new_version: nil, check_pull_requests: nil, resource_checkboxes: [])
      allow(command.args.named).to receive(:to_formulae).and_return([formulae.first])
      allow(GitHub).to receive(:too_many_open_prs?).and_return(false)
      allow(Homebrew::Bump).to receive(:create_pr)
      tap.alias_dir.mkpath
      formulae.each do |formula|
        allow(Formula).to receive(:[]).with(formula.full_name).and_return(formula)
        allow(Formula).to receive(:[]).with(formula.name).and_return(formula)
        allow(formula).to receive(:aliases).and_return(["#{formula.name}@1"])
        FileUtils.ln_s formula.path, tap.alias_dir/"#{formula.name}@1"
      end
    end

    def formula_contents
      formulae.map { |formula| formula.path.read }
    end

    def alias_targets
      tap.alias_dir.children.to_h { |path| [path, path.readlink] }
    end

    test_each(%w[first second]) do |failed_formula|
      describe "when #{failed_formula} fails audit" do
        before do
          allow(command).to receive(:system) do |*arguments|
            failed = arguments.last == failed_formula
            system(failed ? "/usr/bin/false" : "/usr/bin/true")
          end
        end

        it "reports the failed audit" do
          expect { command.run }.to raise_error(SystemExit)
            .and output("Error: `brew audit` failed for #{failed_formula}!\n").to_stderr
        end

        it "restores all formulae" do
          aggregate_failures do
            originals = formula_contents
            expect { command.run }.to raise_error(SystemExit)
            expect(formula_contents).to eq(originals)
          end
        end

        it "restores completed alias moves" do
          aggregate_failures do
            expect { command.run }.to raise_error(SystemExit)
            expect(alias_targets).to eq(formulae.to_h { |formula| [tap.alias_dir/"#{formula.name}@1", formula.path] })
          end
        end
      end
    end

    shared_context "when exporting" do
      let(:options) { ["--no-audit", "--write-pr-to=#{mktmpdir}"] }
    end

    context "when exporting" do
      include_context "when exporting"

      it "restores earlier and partially prepared formulae when release notes fail", :aggregate_failures do
        originals = formula_contents
        allow(command).to receive(:github_release_notes)
          .and_invoke(->(*_) { "" }, ->(*_) { raise IOError, "notes" })

        expect { command.run }.to raise_error(IOError, "notes")
        expect(formula_contents).to eq(originals)
      end

      it "preserves an occupied alias and undoes earlier moves", :aggregate_failures do
        destination = tap.alias_dir/"second@2"
        destination.make_symlink("missing")
        aliases = alias_targets

        expect { command.run }.to raise_error(SystemExit).and output(/Alias second@2 already exists/).to_stderr
        expect(alias_targets).to eq(aliases)
      end
    end

    context "when exporting and a formula cannot be restored" do
      subject(:other_paths) { formulae.values_at(0, 2).map(&:path) }

      include_context "when exporting"

      let!(:originals) { other_paths.map(&:read) }

      let!(:aliases) { tap.alias_dir.children.to_h { |path| [path, path.readlink] } }

      let(:path) { formulae.fetch(1).path }

      before do
        allow(path).to receive(:atomic_write).and_call_original
        allow(path).to receive(:atomic_write).with(path.read).and_raise(Errno::EACCES)
        allow(tap).to receive(:git_head).and_return("a" * 40)
      end

      it "restores the other files and aliases", :aggregate_failures do
        expect { command.run }.to raise_error(Errno::EACCES)
        expect(other_paths.map(&:read)).to eq(originals)
        expect(tap.alias_dir.children.to_h { |entry| [entry, entry.readlink] }).to eq(aliases)
      end
    end

    context "with a third-party tap" do
      subject(:tap) { Tap.fetch("user", "repo") }

      def core_contents = "class First < Formula\n  url \"https://brew.sh/core-1.0.tar.gz\"\nend\n"

      let(:core_path) { write_test_file(CoreTap.instance.new_formula_path("first"), core_contents) }

      let(:original_contents) { formulae.map { |formula| formula.path.read } }

      let(:audited_formulae) { [] }

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"user" }

      before do
        core_formula = Formulary.from_contents("first", core_path, core_contents, tap: CoreTap.instance)
        allow(Formula).to receive(:[]).with("first").and_return(core_formula)
        allow(Homebrew::Bump).to receive(:alias_update_pair).and_return(nil)
        original_contents

        allow(command).to receive(:system) do |*arguments|
          audited_formulae << arguments.last
          system "/usr/bin/false"
        end
      end

      it "audits and restores the tapped formula without overwriting the same-named core formula",
         :aggregate_failures do
        expect { command.run }.to raise_error(SystemExit)
        expect(audited_formulae).to eq(["user/repo/first"])
        expect(formulae.map { |formula| formula.path.read }).to eq(original_contents)
        expect(core_path.read).to eq(core_contents)
      end
    end

    context "with --write-only" do
      let(:options) { ["--write-only"] }
      let(:formulae) { super().first(1) }

      it "keeps the bumped formula and renamed alias when audit fails", :aggregate_failures do
        allow(command).to receive(:system) { system "/usr/bin/false" }

        expect { command.run }.to raise_error(SystemExit)
          .and output("Error: `brew audit` failed for first!\n").to_stderr
        expect(formulae.fetch(0).path.read).to include('url "https://brew.sh/updated-2.0.tar.gz"')
        expect(tap.alias_dir.children.to_h { |path| [path.basename.to_s, path.readlink] })
          .to eq("first@2" => formulae.fetch(0).path)
      end
    end

    context "with a dry run" do
      let(:options) { ["--dry-run"] }

      it "leaves formula contents and versioned aliases untouched", :aggregate_failures do
        original_contents = formulae.map { |formula| formula.path.read }

        command.run

        expect(formulae.map { |formula| formula.path.read }).to eq(original_contents)
        expect(tap.alias_dir.children.to_h { |path| [path.basename.to_s, path.readlink] })
          .to eq(formulae.to_h { |formula| ["#{formula.name}@1", formula.path] })
      end
    end
  end

  describe "#run" do
    context "with a formula disabled only on the current architecture" do
      let(:formula_path) { CoreTap.instance.new_formula_path("test") }

      before do
        formula_path.dirname.mkpath
        architecture = Hardware::CPU.arm? ? "arm" : "intel"
        formula_path.write <<~RUBY
          class Test < Formula
            url "https://brew.sh/test-1.2.3.tgz"
            sha256 "#{"a" * 64}"

            on_#{architecture} do
              disable! date: "2020-01-01", because: :unmaintained
            end
          end
        RUBY
        formula = Formulary.from_path(formula_path)
        command = described_class.new([
          "--write-only", "--no-audit", "--url=https://brew.sh/test-1.2.4.tgz", "--sha256=#{"b" * 64}", "test"
        ])

        allow(Utils::GemSetup).to receive(:install_bundler_gems!)
        allow(CoreTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                    remote_repository: "Homebrew/homebrew-core", install: nil)
        allow(command).to receive_messages(check_new_version: nil, run_audit: false,
                                           update_matching_version_resources!: {})
        allow(PyPI).to receive(:update_python_resources!)
        allow(command.args.named).to receive(:to_formulae).and_return([formula])
        allow(Formula).to receive(:[]).with("test").and_return(formula)

        command.run
      end

      it "updates the formula" do
        expect(formula_path.read).to include('url "https://brew.sh/test-1.2.4.tgz"')
      end
    end

    context "with a formula disabled only on the current OS" do
      let(:formula_path) { CoreTap.instance.new_formula_path("test") }

      before do
        formula_path.dirname.mkpath
        platform = OS.mac? ? "macos" : "linux"
        formula_path.write <<~RUBY
          class Test < Formula
            url "https://brew.sh/test-1.2.3.tgz"
            sha256 "#{"a" * 64}"

            on_#{platform} do
              disable! date: "2020-01-01", because: :unmaintained
            end
          end
        RUBY
        formula = Formulary.from_path(formula_path)
        command = described_class.new([
          "--write-only", "--no-audit", "--url=https://brew.sh/test-1.2.4.tgz", "--sha256=#{"b" * 64}", "test"
        ])

        allow(Utils::GemSetup).to receive(:install_bundler_gems!)
        allow(CoreTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                    remote_repository: "Homebrew/homebrew-core", install: nil)
        allow(command).to receive_messages(check_new_version: nil, run_audit: false,
                                           update_matching_version_resources!: {})
        allow(PyPI).to receive(:update_python_resources!)
        allow(command.args.named).to receive(:to_formulae).and_return([formula])
        allow(Formula).to receive(:[]).with("test").and_return(formula)

        command.run
      end

      it "updates the formula" do
        expect(formula_path.read).to include('url "https://brew.sh/test-1.2.4.tgz"')
      end
    end

    def stub_resource_bump(command, formula, resource_path, forced:)
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(CoreTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                  remote_repository: "Homebrew/homebrew-core")
      allow(command).to receive(:check_new_version)
      allow(command).to receive(:fetch_resource_and_forced_version).and_return([resource_path, forced])
      allow(command).to receive_messages(run_audit: false, update_matching_version_resources!: {})
      allow(PyPI).to receive(:update_python_resources!)
      allow(Utils::Tar).to receive(:validate_file).with(resource_path)
      allow(command.args.named).to receive(:to_formulae).and_return([formula])
      allow(Formula).to receive(:[]).with(formula.name).and_return(formula)
    end

    context "with an Apache mirror" do
      let!(:formula_path) do
        write_test_file(CoreTap.instance.new_formula_path("couchdb"), <<~RUBY)
          class Couchdb < Formula
            url "https://www.apache.org/dyn/closer.lua?path=couchdb/source/3.5.1/apache-couchdb-3.5.1.tar.gz"
            mirror "https://archive.apache.org/dist/couchdb/source/3.5.1/apache-couchdb-3.5.1.tar.gz"
            sha256 "#{"a" * 64}"
          end
        RUBY
      end

      let(:resource_path) { write_test_file(mktmpdir/"apache-couchdb-3.5.2.tar.gz", "couchdb") }

      let(:command) { described_class.new(["--write-only", "--no-audit", "--version=3.5.2", "couchdb"]) }

      let(:expected_stanzas) { "  mirror #{updated_mirror.inspect}\n  sha256 #{resource_path.sha256.inspect}\n" }

      def updated_mirror = "https://archive.apache.org/dist/couchdb/source/3.5.2/apache-couchdb-3.5.2.tar.gz"

      before do
        clear_formula_caches
        formula = Formulary.from_contents("couchdb", formula_path, formula_path.read)
        stub_resource_bump(command, formula, resource_path, forced: false)
      end

      it "passes the updated mirror as a string literal", :aggregate_failures do
        expect_any_instance_of(Utils::AST::FormulaAST).to receive(:add_stable_stanzas_after) do |_, name, stanzas|
          expect([name, stanzas]).to match([:url, include([:mirror, "mirror #{updated_mirror.inspect}"])])
        end
        command.run
      end

      it "writes the updated mirror before the checksum" do
        allow_any_instance_of(Utils::AST::FormulaAST).to receive(:add_stable_stanzas_after) do |ast, name, stanzas|
          ast.add_stanzas_after(name, stanzas, parent: ast.stanza(:stable, type: :block_call))
        end
        command.run
        expect(formula_path.read).to include(expected_stanzas)
      end
    end

    context "with a version shaped like a stanza" do
      let(:payload) do
        # An upstream version string shaped like a `version` stanza would otherwise
        # be spliced into the formula as Ruby source rather than as data. The
        # interpolation is escaped, and inert if it were ever evaluated.
        "version \"1.0\#{RUBY_VERSION}\""
      end

      let(:command) { described_class.new(["--write-only", "--no-audit", "--version=#{payload}", "versionball"]) }

      before do
        formula_path = write_test_file(CoreTap.instance.new_formula_path("versionball"), <<~RUBY)
          class Versionball < Formula
            url "https://brew.sh/versionball-1.0.tar.gz"
            sha256 "#{"a" * 64}"
          end
        RUBY
        clear_formula_caches
        formula = Formulary.from_contents("versionball", formula_path, formula_path.read)

        resource_path = mktmpdir/"versionball-2.0.tar.gz"
        resource_path.write("versionball")
        stub_resource_bump(command, formula, resource_path, forced: true)
      end

      it "adds a forced version as a string literal", :aggregate_failures do
        expect_any_instance_of(Utils::AST::FormulaAST)
          .to receive(:add_stable_stanzas_after) do |_formula_ast, name, stanzas|
          expect([name, stanzas]).to match([:url, include([:version, "version #{payload.inspect}"])])
        end
        # Substituting the version into the URL makes the formula invalid, so the
        # run cannot finish; this example covers how the stanza value is rendered.
        expect { command.run }.to raise_error(FormulaValidationError)
      end
    end

    context "with a version containing backslash sequences" do
      let!(:formula_path) do
        write_test_file(CoreTap.instance.new_formula_path("versionball"), <<~RUBY)
          class Versionball < Formula
            url "https://brew.sh/v1/versionball_1_0/versionball-1.0.tar.gz"
            sha256 "#{"a" * 64}"
          end
        RUBY
      end

      before do
        command = described_class.new(["--write-only", "--no-audit", "--version=2\\0.0", "versionball"])
        clear_formula_caches
        formula = Formulary.from_contents("versionball", formula_path, formula_path.read)
        resource_path = write_test_file(mktmpdir/"versionball.tar.gz", "versionball")
        stub_resource_bump(command, formula, resource_path, forced: true)

        command.run
      end

      it "substitutes the version into the URL literally" do
        expect(formula_path.read)
          .to include("https://brew.sh/v2\\0/versionball_2\\0_0/versionball-2\\0.0.tar.gz".inspect)
      end
    end
  end

  shared_context "with a patch in the formula being bumped" do
    subject(:remaining_source) do
      ast = Utils::AST::FormulaAST.new(formula_contents)
      ast.remove_patches do |node|
        ast.patches_for_removal(node) { |urls| (urls - included_urls).empty? }
      end
      ast.process
    end

    def patch_url = "https://github.com/example/project/commit/#{"a" * 40}.patch"
    let(:included_urls) { [patch_url] }
    let(:patch) do
      <<~RUBY.chomp
        patch do
          url "#{patch_url}"
          sha256 "#{"b" * 64}"
        end
      RUBY
    end
    let(:formula_contents) { "class Foo < Formula\n#{patch}\nend\n" }

    def release_url = "https://github.com/example/project/archive/v2.0.tar.gz"
    let(:inclusion) { instance_double(GitHub::PatchInclusion) }

    before do
      allow(GitHub::PatchInclusion).to receive(:new).and_return(inclusion)
      allow(inclusion).to receive(:removal_reason)
        .with(anything, source_url: release_url, tag: nil, revision: nil) do |url|
          "Included" if included_urls.include?(url)
        end
    end

    def valid_patch_bump?(original, proposal)
      header = "class Foo < Formula"
      Utils::AST::FormulaAST.valid_bump?(original.sub(header, "#{header}\nurl '#{release_url.sub("v2", "v1")}'"),
                                         proposal.sub(header, "#{header}\nurl '#{release_url}'"))
    end
  end

  describe "patch removal during a formula bump" do
    include_context "with a patch in the formula being bumped"

    it "retains a whole patch without evidence for the proposed release" do
      other_patch = patch.sub("a" * 40, "c" * 40)
      base = formula_contents.sub(patch, other_patch)
      expect(valid_patch_bump?(base, base.sub("#{other_patch}\n", ""))).to be(false)
    end

    it "uses the proposed Git tag and revision to check patch inclusion", :aggregate_failures do
      git = "https://github.com/example/project.git"
      sha = "f" * 40
      base = formula_contents.sub("Formula\n", "Formula\nurl '#{git}', tag: 'v1', revision: '#{"0" * 40}'\n")
      proposed = base.sub("'v1'", "'v2'").sub("0" * 40, sha).sub("#{patch}\n", "")
      expect(inclusion).to receive(:removal_reason)
        .with(patch_url, source_url: git, tag: "v2", revision: sha)
        .and_return("Included")
      expect(Utils::AST::FormulaAST.valid_bump?(base, proposed, version: "2")).to be(true)
    end

    it "preserves a platform wrapper containing another release declaration" do
      platform = "on_macos do\nsha256 '#{"b" * 64}'\n#{patch}\nend"
      base = formula_contents.sub(patch, platform)
      expect(valid_patch_bump?(base, base.sub("#{platform}\n", ""))).to be(false)
    end

    it "accepts removing only the formula copy of an identical resource patch" do
      resource = "resource 'bar' do\n#{patch}\nend\n"
      source = "class Foo < Formula\n#{patch}\n#{resource}end\n"
      proposals = [source.sub("#{patch}\n", ""), source.sub(resource, "resource 'bar' do\nend\n")]
      expect(proposals.map { |proposal| valid_patch_bump?(source, proposal) }).to eq([true, false])
    end

    it "keeps stable-scoped patches when validating a bump" do
      source = "class Foo < Formula\nstable do\nurl 'https://example.org/foo.tar.gz'\n#{patch}\nend\nend\n"
      expect(valid_patch_bump?(source, source.sub("#{patch}\n", ""))).to be(false)
    end

    context "with platform blocks inside a patch" do
      let(:formula_contents) do
        <<~RUBY
          class Foo < Formula
            patch :p2 do
              directory "src"
              on_linux do
                on_intel do
                  url "#{patch_url}"
                  sha256 "#{"b" * 64}"
                  type :backport
                  resolves "https://github.com/example/project/pull/" + "1"
                end
              end
            end
          end
        RUBY
      end

      it "removes a patch with a strip level and directory without evaluating annotations" do
        expect(remaining_source).to eq("class Foo < Formula\nend\n")
      end
    end

    it "retains patches in stable, HEAD, resources and Ruby conditionals" do
      expect(["stable do", "head do", 'resource "foo" do', "if OS.linux?"].map do |opening|
        source = "class Foo < Formula\n#{opening}\n#{patch}\nend\nend\n"
        ast = Utils::AST::FormulaAST.new(source)
        blocks = ast.children.fetch(0).each_node(:block).grep(Utils::AST::BlockNode)
        ast.patches_for_removal(blocks.select { |block| block.method_name == :patch }.fetch(0)) { true }
      end).to all(be_empty)
    end
  end

  describe "patch removal during a formula bump with separate platform patches" do
    include_context "with a patch in the formula being bumped"

    def other_url = "https://github.com/example/project/commit/#{"c" * 40}.patch"
    let(:left_branch) { "on_macos do\nurl '#{patch_url}'\nsha256 '#{"b" * 64}'\nend\n" }
    let(:right_branch) { "on_linux do\nurl '#{other_url}'\nsha256 '#{"d" * 64}'\nend\n" }
    let(:patch) { "patch do\n#{left_branch}#{right_branch}end" }

    it "accepts removal of the macOS branch and checks the retained Linux patch" do
      proposals = [remaining_source, remaining_source.sub("d" * 64, "e" * 64)]
      expect(proposals.map { |proposal| valid_patch_bump?(formula_contents, proposal) })
        .to eq([true, false])
    end

    it "requires evidence for the particular platform branch being removed" do
      expect(valid_patch_bump?(formula_contents, formula_contents.sub(right_branch, ""))).to be(false)
    end

    context "with a dependency between two similar patches" do
      let(:included_urls) { [patch_url, other_url, other_url.sub("c" * 40, "e" * 40)] }

      it "matches the reduced patch on its original side of the dependency" do
        second = patch.sub("c" * 40, "e" * 40)
        base = "class Foo < Formula\n#{patch}\ndepends_on 'bar'\n#{second}\nend\n"
        reduced = "patch do\n#{left_branch}end"
        proposal = base.sub("#{patch}\n", "").sub(second, reduced)
        expect(valid_patch_bump?(base, proposal)).to be(true)
      end
    end

    context "when a resource has the same macOS patch" do
      let(:formula_contents) do
        "class Foo < Formula\nresource 'bar' do\npatch do\n#{left_branch}end\nend\n#{patch}\nend\n"
      end

      it "accepts removal from the formula while keeping the resource patch" do
        expect(valid_patch_bump?(formula_contents, remaining_source)).to be(true)
      end
    end

    context "with a local macOS patch" do
      let(:left_branch) { "on_macos do\nfile 'Patches/foo/mac.patch'\nend\n" }
      let(:included_urls) { [other_url] }

      it "removes the incorporated Linux patch and preserves the local patch" do
        expect(remaining_source).to eq(formula_contents.sub(right_branch, ""))
      end
    end

    context "when all patches are included" do
      let(:included_urls) { [patch_url, other_url] }

      it "removes the whole patch block" do
        expect(remaining_source).to eq("class Foo < Formula\nend\n")
      end
    end

    context "with nested architecture alternatives" do
      let(:arm_branch) { "on_arm do\nurl '#{patch_url}'\nsha256 '#{"b" * 64}'\nend\n" }
      let(:left_branch) do
        "on_macos do\n#{arm_branch}on_intel do\nurl '#{other_url}'\nsha256 '#{"d" * 64}'\nend\nend\n"
      end

      it "removes only the incorporated architecture branch" do
        expect(remaining_source).to eq(formula_contents.sub(arm_branch, ""))
      end

      it "accepts the prepared bump with the remaining architecture branch" do
        expect(valid_patch_bump?(formula_contents, remaining_source)).to be(true)
      end
    end

    it "retains defaults and overlapping platform conditions" do
      expect(["url '#{patch_url}'", "on_arm do\nurl '#{patch_url}'\nend"].map do |default|
        ast = Utils::AST::FormulaAST.new("class Foo < Formula\npatch do\n#{default}\n#{right_branch}end\nend\n")
        node = ast.children.grep(Utils::AST::BlockNode).fetch(0)
        ast.patches_for_removal(node) { |urls| urls == [other_url] }
      end).to all(be_empty)
    end
  end

  describe "#patch_source_ambiguous?" do
    it "ignores URLs in conditional resources" do
      ast = Utils::AST::FormulaAST.new <<~RUBY
        class Foo < Formula
          url "https://example.com/foo.tar.gz"

          if OS.linux?
            resource "helper" do
              url "https://example.com/helper.tar.gz"
            end
          end
        end
      RUBY

      expect(bump_formula_pr.patch_source_ambiguous?(ast)).to be(false)
    end

    it "rejects platform-specific or conditional source overrides" do
      expect(["on_linux do", "if OS.linux?"].map do |opening|
        ast = Utils::AST::FormulaAST.new("class Foo < Formula\nurl 'https://example.com/foo.tar.gz'\n" \
                                         "#{opening}\nurl 'https://example.com/linux.tar.gz'\nend\nend\n")
        bump_formula_pr.patch_source_ambiguous?(ast)
      end).to all(be(true))
    end
  end

  describe "::check_throttle" do
    let(:tap) { Tap.fetch("test", "tap") }

    let(:f_throttle) do
      formula("throttle-test") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.2.3.tgz"

        livecheck do
          throttle 5
        end
      end
    end

    let(:f_throttle_days) do
      formula("throttle-days-test") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.2.3.tgz"

        livecheck do
          throttle days: 1
        end
      end
    end

    let(:throttle_days_error) { "Error: throttle-days-test should only be updated every 1 day\n" }

    context "when formula is not in a tap" do
      it "outputs nothing" do
        allow(f).to receive(:tap).and_return(nil)

        expect { bump_formula_pr.check_throttle(f, "1.2.4") }.not_to output.to_stderr
      end
    end

    context "when a livecheck throttle value isn't present" do
      it "does not throttle" do
        allow(f).to receive(:tap).and_return(tap)

        expect { bump_formula_pr.check_throttle(f, "1.2.4") }.not_to output.to_stderr
      end
    end

    context "when patch version is a multiple of throttle rate" do
      it "does not throttle" do
        allow(f_throttle).to receive(:tap).and_return(tap)

        expect { bump_formula_pr.check_throttle(f_throttle, "1.2.5") }.not_to output.to_stderr
      end
    end

    context "when patch version is not a multiple of throttle rate" do
      it "throttles version" do
        allow(f_throttle).to receive(:tap).and_return(tap)

        expect do
          bump_formula_pr.check_throttle(f_throttle, "1.2.4")
        rescue SystemExit
          nil
        end.to output("Error: throttle-test should only be updated every 5 releases on multiples of 5\n").to_stderr
      end
    end

    context "when only throttle days is set" do
      before do
        allow(f_throttle_days).to receive(:tap).and_return(tap)
      end

      it "throttles version when throttle interval has not elapsed" do
        allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(false)

        expect do
          bump_formula_pr.check_throttle(f_throttle_days, "1.2.4")
        rescue SystemExit
          next
        end.to output(throttle_days_error).to_stderr
      end

      it "does not throttle when throttle interval has elapsed" do
        allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(true)

        expect do
          bump_formula_pr.check_throttle(f_throttle_days, "1.2.4")
        end.not_to output.to_stderr
      end
    end

    context "when only throttle days is set and throttle interval has not elapsed" do
      before do
        allow(f_throttle_days).to receive(:tap).and_return(tap)

        allow(Homebrew::Livecheck).to receive(:throttle_interval_elapsed?).and_return(false)
      end

      it "throttles version" do
        expect do
          bump_formula_pr.check_throttle(f_throttle_days, "1.2.4")
        rescue SystemExit
          next
        end.to output(throttle_days_error).to_stderr
      end
    end
  end

  describe "::update_matching_version_resources!" do
    let(:f) do
      formula("test") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.2.3.tgz"

        resource "parent" do
          url "https://brew.sh/parent-1.2.3.tar.gz"
          livecheck do
            formula :parent
          end
        end

        resource "no-parent" do
          url "https://brew.sh/no-parent-1.2.3.tar.gz"
        end
      end
    end
    let(:resource) { f.resource("parent") }
    let(:version) { "1.2.4" }

    it "only updates `:parent` resource", :aggregate_failures do
      expect(bump_formula_pr).to receive(:update_resource_block!).with(f, resource, version).and_return(:success)
      expect(bump_formula_pr.update_matching_version_resources!(f, version:)).to eq({ "parent" => :success })
    end

    it "does not update `:parent` resource if set in `--resource-versions`", :aggregate_failures do
      resource_versions = { "parent" => { current_version: "1.2.3", latest_version: version } }
      expect(bump_formula_pr).not_to receive(:update_resource_block!)
      expect(bump_formula_pr.update_matching_version_resources!(f, version:, resource_versions:)).to eq({})
    end
  end

  describe "::update_resources!" do
    let(:f) do
      formula("test") do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/test-1.0.0.tgz"

        resource "foo" do
          url "https://brew.sh/foo-1.2.3.tar.gz"
        end
      end
    end
    let(:r) { f.resource("foo") }

    it "updates to requested version", :aggregate_failures do
      version = "2.1.0"
      resource_versions = { "foo" => { current_version: "1.2.3", latest_version: version } }
      expect(bump_formula_pr).to receive(:update_resource_block!).with(f, r, version).and_return(:success)
      expect(bump_formula_pr.update_resources!(f, resource_versions:)).to eq({ "foo" => :success })
    end

    context "with a forced resource version" do
      let!(:payload) do
        # As for the formula stanza, a resource version shaped like a `version`
        # stanza would otherwise be spliced in as Ruby source.
        "version \"1.0\#{RUBY_VERSION}\""
      end

      let!(:formula_path) do
        write_test_file(CoreTap.instance.new_formula_path("resourceball"), <<~RUBY)
          class Resourceball < Formula
            url "https://brew.sh/resourceball-1.0.tar.gz"

            resource "foo" do
              url "https://brew.sh/foo-1.2.3.tar.gz"
              sha256 "#{"b" * 64}"
            end
          end
        RUBY
      end

      before do
        clear_formula_caches
        formula = Formulary.from_contents("resourceball", formula_path, formula_path.read)

        resource_path = mktmpdir/"foo.tar.gz"
        resource_path.write("foo")
        allow(bump_formula_pr).to receive(:fetch_resource_and_forced_version).and_return([resource_path, true])
        allow(Utils::Tar).to receive(:validate_file).with(resource_path)

        resource_versions = { "foo" => { current_version: "1.2.3", latest_version: payload } }
        bump_formula_pr.update_resources!(formula, resource_versions:)
      end

      it "adds the version as a string literal" do
        expect(formula_path.read).to include("version #{payload.inspect}")
      end
    end

    context "with an explicit resource version that the new URL also contains" do
      let(:resource_path) { mktmpdir/"foo.tar.gz" }

      before do
        resource_path.write("foo")
        allow_any_instance_of(Resource).to receive(:fetch).and_return(resource_path)
        allow(Utils::Tar).to receive(:validate_file).with(resource_path)
      end

      def updated_formula(resource_stanzas)
        formula_path = write_test_file(CoreTap.instance.new_formula_path("versionedresourceball"), <<~RUBY)
          class Versionedresourceball < Formula
            url "https://brew.sh/versionedresourceball-1.0.tar.gz"

            resource "foo" do
              #{resource_stanzas}
            end
          end
        RUBY
        clear_formula_caches
        formula = Formulary.from_contents("versionedresourceball", formula_path, formula_path.read)
        resource_versions = { "foo" => { current_version: "1.2.3", latest_version: "1.3.0" } }
        bump_formula_pr.update_resources!(formula, resource_versions:)
        formula_path.read
      end

      it "updates the version of an archive resource" do
        archive = %Q(url "https://brew.sh/foo-1.2.3.tar.gz"\nversion "1.2.3"\nsha256 "#{"b" * 64}")

        expect(updated_formula(archive)).to include('version "1.3.0"')
      end

      it "updates the version of a Git resource" do
        allow(Utils).to receive(:popen_read).and_call_original
        allow(Utils).to receive(:popen_read)
          .with("git", "-C", resource_path.to_s, "rev-parse", "-q", "--verify", "HEAD")
          .and_return("#{"b" * 40}\n")
        git = %Q(url "https://brew.sh/foo.git", tag: "v1.2.3", revision: "#{"a" * 40}"\nversion "1.2.3")

        expect(updated_formula(git)).to include('version "1.3.0"')
      end
    end

    context "for a git resource" do
      let!(:formula_path) do
        write_test_file(CoreTap.instance.new_formula_path("gitresourceball"), <<~RUBY)
          class Gitresourceball < Formula
            url "https://brew.sh/gitresourceball-1.0.tar.gz"

            resource "foo" do
              url "https://brew.sh/foo.git",
                  tag:      "v1.2.3",
                  revision: "#{"a" * 40}"
            end
          end
        RUBY
      end

      let(:test_formula) { Formulary.from_contents("gitresourceball", formula_path, formula_path.read) }

      before do
        clear_formula_caches
        test_formula

        allow(bump_formula_pr).to receive(:fetch_resource_and_forced_version).and_return([mktmpdir, false])
        allow(Utils).to receive(:popen_read).and_return("#{"b" * 40}\n")
      end

      it "updates tag and revision", :aggregate_failures do
        resource_versions = { "foo" => { current_version: "1.2.3", latest_version: "2.0.0" } }

        expect(bump_formula_pr.update_resources!(test_formula, resource_versions:)).to eq({ "foo" => :success })
        expect(formula_path.read).to include('tag:      "v2.0.0"')
        expect(formula_path.read).to include("revision: \"#{"b" * 40}\"")
      end
    end

    context "with an untagged git resource" do
      subject(:test_formula) { Formulary.from_contents("gitresourceball", formula_path, formula_path.read) }

      let!(:old_revision) { "b" * 40 }

      let!(:new_revision) { "a" * 40 }

      let!(:formula_path) do
        write_test_file(CoreTap.instance.new_formula_path("gitresourceball"), <<~RUBY)
          class Gitresourceball < Formula
            url "https://brew.sh/gitresourceball-1.0.tar.gz"

            resource "foo" do
              url "https://brew.sh/foo.git",
                  revision: "#{old_revision}"
              version "#{old_revision}"
            end
          end
        RUBY
      end

      before do
        clear_formula_caches
        test_formula

        resource = Resource.new("foo")
        allow(Resource).to receive(:new).with("foo").and_return(resource)
        allow(Resource).to receive(:new).with("gitresourceball").and_return(instance_double(Resource))
        allow(resource).to receive(:fetch).and_return(mktmpdir)
      end

      it "updates the revision", :aggregate_failures do
        resource_versions = { "foo" => { current_version: old_revision, latest_version: new_revision } }

        expect(bump_formula_pr.update_resources!(test_formula, resource_versions:)).to eq({ "foo" => :success })
        expect(formula_path.read).to include("revision: \"#{new_revision}\"", "version \"#{new_revision}\"")
      end
    end

    context "for a non-git resource carrying a tag" do
      let!(:formula_path) do
        write_test_file(CoreTap.instance.new_formula_path("tarballwithtag"), <<~RUBY)
          class Tarballwithtag < Formula
            url "https://brew.sh/tarballwithtag-1.0.tar.gz"

            resource "foo" do
              url "https://brew.sh/foo-1.2.3.tar.gz", tag: "v1.2.3"
              sha256 "#{"a" * 64}"
            end
          end
        RUBY
      end

      let(:test_formula) { Formulary.from_contents("tarballwithtag", formula_path, formula_path.read) }

      let(:resource_path) { mktmpdir/"foo-2.0.0.tar.gz" }

      before do
        clear_formula_caches
        test_formula

        resource_path.write "test"
        allow(bump_formula_pr).to receive(:fetch_resource_and_forced_version).and_return([resource_path, false])
        allow(Utils::Tar).to receive(:validate_file).with(resource_path)
      end

      it "updates the URL", :aggregate_failures do
        resource_versions = { "foo" => { current_version: "1.2.3", latest_version: "2.0.0" } }

        expect(bump_formula_pr.update_resources!(test_formula, resource_versions:)).to eq({ "foo" => :success })
        expect(formula_path.read).to include("https://brew.sh/foo-2.0.0.tar.gz")
        expect(formula_path.read).to include(%Q(sha256 "#{resource_path.sha256}"))
      end
    end

    it "reports git resources whose tag does not change" do
      formula_path = write_test_file(CoreTap.instance.new_formula_path("sametagball"), <<~RUBY)
        class Sametagball < Formula
          url "https://brew.sh/sametagball-1.0.tar.gz"

          resource "foo" do
            url "https://brew.sh/foo.git",
                tag:      "stable",
                revision: "#{"a" * 40}"
          end
        end
      RUBY
      clear_formula_caches
      formula = Formulary.from_contents("sametagball", formula_path, formula_path.read)

      resource_versions = { "foo" => { current_version: "1.2.3", latest_version: "2.0.0" } }

      expect(bump_formula_pr.update_resources!(formula, resource_versions:)).to eq({ "foo" => :tag_unchanged })
    end

    it "reports git resources where new revision cannot be detected from new version" do
      formula_path = write_test_file(CoreTap.instance.new_formula_path("sametagball"), <<~RUBY)
        class Sametagball < Formula
          url "https://brew.sh/sametagball-1.0.tar.gz"

          resource "foo" do
            url "https://brew.sh/foo.git",
                revision: "#{"a" * 40}"
            version "1.2.3"
          end
        end
      RUBY
      clear_formula_caches
      formula = Formulary.from_contents("sametagball", formula_path, formula_path.read)

      resource = Resource.new("foo")
      allow(Resource).to receive(:new).with("foo").and_return(resource)
      allow(Resource).to receive(:new).with("sametagball").and_return(instance_double(Resource))
      allow(resource).to receive(:fetch).and_return(mktmpdir)

      resource_versions = { "foo" => { current_version: "1.2.3", latest_version: "2.0.0" } }

      expect(bump_formula_pr.update_resources!(formula, resource_versions:)).to eq({ "foo" => :revision_unresolved })
    end

    it "downgrades to requested version", :aggregate_failures do
      version = "0.1.2"
      resource_versions = { "foo" => { current_version: "1.2.3", latest_version: version } }
      expect(bump_formula_pr).to receive(:update_resource_block!).with(f, r, version).and_return(:success)
      expect(bump_formula_pr.update_resources!(f, resource_versions:)).to eq({ "foo" => :downgraded })
    end

    it "returns update failures", :aggregate_failures do
      version = "0.1.2"
      resource_versions = { "foo" => { current_version: "1.2.3", latest_version: version } }
      expect(bump_formula_pr).to receive(:update_resource_block!).with(f, r, version).and_return(:url_unchanged)
      expect(bump_formula_pr.update_resources!(f, resource_versions:)).to eq({ "foo" => :url_unchanged })
    end
  end

  it "replaces a formula archive and its checksum together" do
    ast = Utils::AST::FormulaAST.new("class Test < Formula\n  url \"old\"\n  sha256 \"abc\"\nend\n")
    bump_formula_pr.update_source_stanzas(ast, f, url: "new", sha256: "def")
    expect(ast.process).to include('url "new"', 'sha256 "def"')
  end

  it "rejects a source change which would downgrade the formula" do
    expect { bump_formula_pr.check_version_increase(Version.new("2.0"), Version.new("1.0")) }
      .to raise_error(SystemExit)
  end

  it "leaves a source with no patches without removal notes" do
    ast = Utils::AST::FormulaAST.new("class Test < Formula\n  url \"old\"\nend\n")
    expect(bump_formula_pr.remove_included_patches(ast, GitHub::PatchInclusion.new, url: "new")).to be_empty
  end

  it "rejects a source change which would keep the formula version" do
    expect { bump_formula_pr.check_version_increase(Version.new("1.0"), Version.new("1.0")) }
      .to raise_error(SystemExit)
      .and output(/the new version\nand old version are both 1\.0\./).to_stderr
  end

  it "omits the release notes of a GitHub release that does not exist" do
    allow(GitHub::API).to receive(:open_rest).and_raise(GitHub::API::HTTPNotFoundError.new("Not Found"))

    expect(bump_formula_pr.github_release_notes("https://github.com/example/project/archive/refs/tags/v1.2.4.tar.gz",
                                                Set.new)).to eq("")
  end

  describe "#update_source_stanzas" do
    def updated_source(stanzas, **options)
      ast = Utils::AST::FormulaAST.new("class Test < Formula\n#{stanzas}end\n")
      bump_formula_pr.update_source_stanzas(ast, f, **options)
      ast.process
    end

    it "replaces the tag and revision of a Git source" do
      source = updated_source(%Q(  url "https://brew.sh/test.git", tag: "v1.2.3", revision: "aaa"\n),
                              url: nil, tag: "v1.2.4", revision: "bbb")

      expect(source).to include('url "https://brew.sh/test.git", tag: "v1.2.4", revision: "bbb"')
    end

    it "replaces the URL and revision of an untagged Git source" do
      source = updated_source(%Q(  url "https://brew.sh/test.git", revision: "aaa"\n),
                              url: "https://brew.sh/moved.git", revision: "bbb")

      expect(source).to include('url "https://brew.sh/moved.git", revision: "bbb"')
    end

    it "requires a revision for a source without a checksum" do
      expect { updated_source(%Q(  url "https://brew.sh/test.git", revision: "aaa"\n), url: nil) }
        .to raise_error(SystemExit)
        .and output("Error: test: no new revision found!\n").to_stderr
    end

    it "replaces an existing `version`" do
      source = updated_source(%Q(  url "old"\n  version "1.2.3"\n  sha256 "abc"\n),
                              url: "new", sha256: "def", version: "1.2.4")

      expect(source).to include('version "1.2.4"')
    end

    it "removes an existing `version` for a zero version" do
      source = updated_source(%Q(  url "old"\n  version "1.2.3"\n  sha256 "abc"\n),
                              url: "new", sha256: "def", version: "0")

      expect(source).not_to include("version")
    end
  end

  describe "updating the resources of a formula" do
    def formula_path = CoreTap.instance.new_formula_path("resourceball")

    let(:resource_path) { write_test_file(mktmpdir/"foo.tar.gz", "foo") }
    let(:fetched_resources) { [] }
    let(:resource_stanzas) do
      <<~RUBY
        url "https://brew.sh/foo-1.2.3.tar.gz"
        mirror "https://mirror.brew.sh/foo-1.2.3.tar.gz"
        sha256 "#{"b" * 64}"
      RUBY
    end
    let(:resourceball) do
      write_test_file(formula_path, <<~RUBY)
        class Resourceball < Formula
          url "https://brew.sh/resourceball-1.0.tar.gz"

          resource "foo" do
            #{resource_stanzas}
          end
        end
      RUBY
      clear_formula_caches
      Formulary.from_contents("resourceball", formula_path, formula_path.read)
    end

    before do
      allow(PyPI).to receive(:update_python_resources!)
      allow(Utils::Tar).to receive(:validate_file).with(resource_path)
      allow_any_instance_of(Resource).to receive(:fetch) do |resource|
        fetched_resources << resource
        resource_path
      end
    end

    def update_foo(latest_version)
      resource_versions = { "foo" => { current_version: "1.2.3", latest_version: } }
      bump_formula_pr.update_resources!(resourceball, resource_versions:)
    end

    def resource_checkboxes(resource_versions)
      described_class.new(["--resource-versions=#{resource_versions}", "resourceball"])
                     .resource_checkboxes(resourceball, formula_path.read, Version.new("1.1"))
    end

    it "asks for resources that were not updated automatically to be checked" do
      expect(described_class.new(["resourceball"])
                            .resource_checkboxes(resourceball, formula_path.read, Version.new("1.1")))
        .to eq(["- [ ] `resource` blocks have been checked for updates."])
    end

    it "lists the resources whose versions are unknown" do
      expect(resource_checkboxes([{ name: "foo", current_version: "1.2.3" }].to_json))
        .to include("  - Resource `foo` failed to auto-update (version_unknown).\n")
    end

    it "warns about resources downgraded to the latest upstream version" do
      expect(resource_checkboxes([{ name: "foo", current_version: "1.2.3", latest_version: "1.2.2" }].to_json))
        .to eq(["**Warning:** `foo` was downgraded to match the latest upstream version."])
    end

    it "ignores resource versions that are not valid JSON" do
      expect { resource_checkboxes("{") }.to output(/^Warning: Failed to parse --resource-versions JSON: /).to_stderr
    end

    it "updates the URL, mirror and checksum of an outdated resource" do
      update_foo("1.3.0")

      expect(formula_path.read).to include('url "https://brew.sh/foo-1.3.0.tar.gz"',
                                           'mirror "https://mirror.brew.sh/foo-1.3.0.tar.gz"',
                                           %Q(sha256 "#{resource_path.sha256}"))
    end

    it "leaves a resource that is already at the latest version" do
      expect(update_foo("1.2.3")).to eq({ "foo" => :up_to_date })
    end

    it "reports a resource that cannot be fetched" do
      allow_any_instance_of(Resource).to receive(:fetch).and_raise("download failed")

      expect(update_foo("1.3.0")).to eq({ "foo" => :fetch_failed })
    end

    context "when the resource URL does not contain the version" do
      let(:resource_stanzas) { %Q(url "https://brew.sh/foo.tar.gz"\nversion "1.2.3"\nsha256 "#{"b" * 64}") }

      it "reports that the URL is unchanged" do
        expect(update_foo("1.3.0")).to eq({ "foo" => :url_unchanged })
      end
    end

    context "when the version cannot be detected from the new resource URL" do
      let(:resource_stanzas) { %Q(url "https://brew.sh/foo-1.2.3.tar.gz"\nversion "1.2.3"\nsha256 "#{"b" * 64}") }

      it "replaces the `version` of the resource" do
        update_foo("1.3.0+1")

        expect(formula_path.read).to include('version "1.3.0+1"')
      end
    end

    context "with a Git resource that has an explicit download strategy" do
      let(:resource_stanzas) { %Q(url "https://brew.sh/foo", using: :git, tag: "v1.2.3", revision: "#{"a" * 40}") }

      def stub_revision(revision)
        allow(Utils).to receive(:popen_read).and_call_original
        allow(Utils).to receive(:popen_read)
          .with("git", "-C", resource_path.to_s, "rev-parse", "-q", "--verify", "HEAD")
          .and_return(revision)
      end

      it "fetches the new tag with that download strategy" do
        stub_revision("#{"b" * 40}\n")
        update_foo("1.3.0")

        expect(fetched_resources.map { |resource| [resource.using, resource.specs[:tag]] }).to eq([[:git, "v1.3.0"]])
      end

      it "reports a new tag that cannot be resolved to a revision" do
        stub_revision("")

        expect(update_foo("1.3.0")).to eq({ "foo" => :revision_unresolved })
      end

      it "adds a `version` that cannot be detected from the new tag" do
        stub_revision("#{"b" * 40}\n")
        update_foo("1.3.0+1")

        expect(formula_path.read).to include('version "1.3.0+1"')
      end
    end
  end

  describe "#prepare_formula_bump" do
    def formula_path = CoreTap.instance.new_formula_path("sourceball")
    def archive = %Q(  url "https://brew.sh/sourceball-1.2.3.tar.gz"\n  sha256 "#{"a" * 64}"\n)
    def tagged = %Q(  url "https://brew.sh/sourceball.git", tag: "v1.2.3", revision: "#{"a" * 40}"\n)
    def untagged = %Q(  url "https://brew.sh/sourceball.git", revision: "#{"a" * 40}"\n  version "1.2.3"\n)
    def new_archive = ["--url=https://brew.sh/sourceball-1.2.4.tar.gz", "--sha256=#{"b" * 64}"]

    before do
      allow(GitHub).to receive(:check_for_duplicate_pull_requests)
      allow(PyPI).to receive(:update_python_resources!)
    end

    def prepare_bump(stanzas, *flags)
      write_test_file(formula_path, "class Sourceball < Formula\n#{stanzas}end\n")
      clear_formula_caches
      described_class.new([*flags, "sourceball"]).prepare_formula_bump(
        "sourceball", Formula["sourceball"], CoreTap.instance, "Homebrew/homebrew-core",
        added_release_info: Set.new, patch_inclusion: GitHub::PatchInclusion.new
      )
    end

    it "warns about resources that may need to be updated" do
      resource = %Q(  resource "foo" do\n    url "https://brew.sh/foo-1.0.tar.gz"\n    sha256 "#{"c" * 64}"\n  end\n)

      expect { prepare_bump(archive + resource, "--write-only", *new_archive) }
        .to output(/^Warning: This formula has resources that may need to be updated\.$/).to_stderr
    end

    it "bumps a Git formula to the given tag and revision" do
      prepare_bump(tagged, "--tag=v1.2.4", "--revision=#{"b" * 40}")

      expect(formula_path.read).to include(%Q(tag: "v1.2.4", revision: "#{"b" * 40}"))
    end

    it "checks for duplicate pull requests for the version of the given tag" do
      expect(GitHub).to receive(:check_for_duplicate_pull_requests).with(
        "sourceball", "Homebrew/homebrew-core",
        version: "1.2.4", state: nil, file: formula_path.relative_path_from(CoreTap.instance.path).to_s,
        quiet: false, official_tap: true
      )

      prepare_bump(tagged, "--tag=v1.2.4", "--revision=#{"b" * 40}")
    end

    it "requires a tag, version or revision for a Git formula" do
      expect { prepare_bump(tagged) }
        .to raise_error(UsageError, /sourceball: no `--tag` or `--version` argument specified!/)
    end

    it "refuses a version whose tag is the current tag" do
      expect { prepare_bump(tagged, "--version=1.2.3") }
        .to raise_error(SystemExit)
        .and output(/the new tag\nand old tag are both v1\.2\.3\.$/).to_stderr
    end

    it "resolves the revision of the tag for the given version" do
      checkout = mktmpdir
      allow_any_instance_of(Resource).to receive(:fetch).and_return(checkout)
      allow(Utils).to receive(:popen_read).and_call_original
      allow(Utils).to receive(:popen_read)
        .with("git", "-C", checkout.to_s, "rev-parse", "-q", "--verify", "HEAD")
        .and_return("#{"c" * 40}\n")

      prepare_bump(tagged, "--version=1.2.4")

      expect(formula_path.read).to include(%Q(tag: "v1.2.4", revision: "#{"c" * 40}"))
    end

    it "bumps an untagged Git formula to the given version and revision" do
      prepare_bump(untagged, "--version=1.2.4", "--revision=#{"b" * 40}")

      expect(formula_path.read).to include(%Q(revision: "#{"b" * 40}"), 'version "1.2.4"')
    end

    it "requires a revision for an untagged Git formula" do
      expect { prepare_bump(untagged, "--version=1.2.4") }
        .to raise_error(SystemExit)
        .and output("Error: sourceball: the current URL requires specifying a `--revision=` argument.\n").to_stderr
    end

    it "requires a URL or version for an archive formula" do
      expect { prepare_bump(archive, "--write-only") }
        .to raise_error(UsageError, /sourceball: no `--url` or `--version` argument specified!/)
    end

    it "refuses a version that does not change the URL" do
      expect { prepare_bump(archive, "--version=1.2.3") }
        .to raise_error(SystemExit)
        .and output(%r{the new URL\nand old URL are both:\n  https://brew\.sh/sourceball-1\.2\.3\.tar\.gz$}).to_stderr
    end

    context "with a formula that has a mirror" do
      let(:mirrored) do
        <<~RUBY.gsub(/^/, "  ")
          url "https://ftp.gnu.org/gnu/sourceball/sourceball-1.2.3.tar.gz"
          mirror "https://ftpmirror.gnu.org/sourceball/sourceball-1.2.3.tar.gz"
          sha256 "#{"a" * 64}"
        RUBY
      end
      let(:new_url) { ["--url=https://ftp.gnu.org/gnu/sourceball/sourceball-1.2.4.tar.gz", "--sha256=#{"b" * 64}"] }

      it "adds the automatic mirror of the new URL" do
        prepare_bump(mirrored, "--write-only", *new_url)

        expect(formula_path.read).to include('mirror "https://ftpmirror.gnu.org/sourceball/sourceball-1.2.4.tar.gz"')
      end

      it "refuses to remove the mirror for an empty `--mirror=`" do
        expect { prepare_bump(mirrored, "--write-only", "--mirror=", *new_url) }
          .to raise_error(SystemExit)
          .and output(/a `--mirror=` argument for updating the mirror URL\(s\) was not specified\.$/).to_stderr
      end

      it "removes the mirror for an empty `--mirror=` with `--force`" do
        expect { prepare_bump(mirrored, "--write-only", "--force", "--mirror=", *new_url) }
          .to output(/^Warning: sourceball: Removing all mirrors because a `--mirror=` argument was not specified\.$/)
          .to_stderr
      end
    end
  end

  describe "#run with a formula in the core tap" do
    let(:formula_path) { CoreTap.instance.new_formula_path("sourceball") }
    let(:pull_request_url) { "https://github.com/Homebrew/homebrew-core/pull/1" }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(CoreTap.instance).to receive_messages(allow_bump?: true, git?: true,
                                                  remote_repository: "Homebrew/homebrew-core")
      allow(GitHub).to receive_messages(too_many_open_prs?: false, check_for_duplicate_pull_requests: nil)
      allow(PyPI).to receive(:update_python_resources!)
      allow(Homebrew::Bump).to receive(:create_pr).and_return(pull_request_url)
    end

    def bump_sourceball(*flags, stanzas: "")
      write_test_file(formula_path, <<~RUBY)
        class Sourceball < Formula
          url "https://brew.sh/sourceball-1.2.3.tar.gz"
          sha256 "#{"a" * 64}"
          #{stanzas}
        end
      RUBY
      clear_formula_caches
      described_class.new([*flags, "--no-audit", "--url=https://brew.sh/sourceball-1.2.4.tar.gz",
                           "--sha256=#{"b" * 64}", "sourceball"]).run
    end

    it "requires `--tag` or `--version` with `--revision`" do
      expect { described_class.new(["--revision=#{"a" * 40}", "sourceball"]).run }
        .to raise_error(UsageError, /`--revision` must be passed with either `--tag` or `--version`!/)
    end

    it "reinstalls the core tap once before refusing a deprecated formula that does not build",
       :aggregate_failures do
      expect(CoreTap.instance).to receive(:install).with(force: true).once

      expect { bump_sourceball(stanzas: 'deprecate! date: "2020-01-01", because: :does_not_build') }
        .to raise_error(SystemExit)
        .and output(/^Error: This formula is deprecated and does not build!$/).to_stderr
    end

    it "refuses to open a pull request when too many are open" do
      allow(GitHub).to receive(:too_many_open_prs?).and_return(true)

      expect { bump_sourceball }
        .to raise_error(SystemExit)
        .and output("Error: You have too many PRs open: close or merge some first!\n").to_stderr
    end

    it "prints the URL of the pull request with `--no-browse`" do
      expect { bump_sourceball("--no-browse") }.to output(/^#{Regexp.escape(pull_request_url)}$/).to_stdout
    end

    it "opens the pull request in the browser" do
      expect(Utils::Browser).to receive(:open).with(pull_request_url)

      bump_sourceball
    end
  end
end
