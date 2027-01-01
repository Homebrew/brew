# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/style"

RSpec.describe Homebrew::DevCmd::StyleCmd do
  sig { returns(Pathname) }
  let(:repository) { mktmpdir }

  it_behaves_like "parseable arguments"

  test_each(%w[package/scripts/postinstall completions/bash/brew Dockerfile]) do |file|
    context "with a change to #{file}" do
      before do
        stub_const("HOMEBREW_REPOSITORY", repository)

        script = repository/file
        script.dirname.mkpath
        script.write "#!/bin/bash\n"
      end

      it "includes it in changed shell files" do
        system "git", "-C", repository.to_s, "init", "--quiet"
        allow(Utils::Git).to receive(:changed_files).with(repository.to_s).and_return([file, "deleted.rb",
                                                                                       "README.md"])

        Dir.chdir(repository) do
          expect(described_class.new(["--changed"]).changed_style_files).to eq([repository/file])
        end
      end
    end
  end

  describe "#run" do
    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(Homebrew::Style).to receive(:check_style_and_print).and_return(true)
    end

    sig { params(changed_files: T::Array[String]).void }
    def check_changed(changed_files)
      system "git", "-C", repository.to_s, "init", "--quiet"
      allow(Utils::Git).to receive(:changed_files).with(repository.to_s).and_return(changed_files)
      Dir.chdir(repository) { described_class.new(["--changed"]).run }
    end

    it "rejects named arguments with --changed" do
      expect { described_class.new(["--changed", "foo.rb"]).run }
        .to raise_error(UsageError, /`--changed` and named arguments are mutually exclusive!/)
    end

    it "checks only changed JSONC definitions" do
      allow(CoreTap.instance).to receive(:path).and_return(repository)
      files = %w[Formula/a/app.jsonc Formula/release.json Casks/app.jsonc]
      files.each { |file| write_test_file(repository/file, "{}") }
      expect(Homebrew::Style).to receive(:check_style_and_print).with([repository/files.first],
                                                                      anything).and_return(true)
      check_changed(files)
    end

    it "checks the changed Ruby files that still exist" do
      FileUtils.touch repository/"changed.rb"
      expect(Homebrew::Style).to receive(:check_style_and_print)
        .with([repository/"changed.rb"], hash_including(except_cops: %w[FormulaAuditStrict]))
        .and_return(true)

      check_changed(["changed.rb", "deleted.rb", "README.md"])
    end

    it "warns without checking anything when no changed file can be style checked", :aggregate_failures do
      expect(Homebrew::Style).not_to receive(:check_style_and_print)

      expect { check_changed(["README.md"]) }
        .to output(/No style checks are available for the changed files\./).to_stderr
    end

    it "checks every file when passed no files" do
      expect(Homebrew::Style).to receive(:check_style_and_print)
        .with([], hash_including(except_cops: %w[FormulaAuditStrict]))
        .and_return(true)

      described_class.new([]).run
    end
  end

  context "with a formula and a cask" do
    sig { returns(Pathname) }
    let!(:formula_file) do
      setup_test_formula "foo", <<~RUBY
        url "https://brew.sh/foo-1.0"

        def install
          bin.install "foo"
          generate_completions_from_executable(bin/"foo", shells: [:zsh])
        end
      RUBY
    end

    before do
      HOMEBREW_LIBRARY.mkpath
      FileUtils.ln_s HOMEBREW_LIBRARY_PATH.parent/".rubocop.yml", HOMEBREW_LIBRARY/".rubocop.yml"
      FileUtils.ln_s HOMEBREW_LIBRARY_PATH, HOMEBREW_LIBRARY/"Homebrew"
    end

    after do
      FileUtils.rm_f HOMEBREW_LIBRARY/".rubocop.yml"
      FileUtils.rm_f HOMEBREW_LIBRARY/"Homebrew"
    end

    it "checks a Formula and Cask", :cask, :integration_test do
      expect do
        brew "style", "--only-cops=Layout/TrailingWhitespace,FormulaAudit/SingleGenerateCompletionsDSLCall",
             formula_file, cask_path("local-caffeine")
      end.to be_a_success
    end
  end
end
