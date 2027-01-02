# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/typecheck"

RSpec.describe Homebrew::DevCmd::Typecheck do
  it_behaves_like "parseable arguments"
  it_behaves_like "a documented command", "typecheck"

  describe "#trim_rubocop_rbi" do
    let(:rbi_file) { Pathname.new("#{TEST_FIXTURE_DIR}/rubocop@x.x.x.rbi") }

    let(:typecheck) { described_class.new([]) }

    let(:old_content) { rbi_file.read }

    before do
      allow(Dir).to receive(:glob).and_return([rbi_file.to_s])

      old_content
    end

    after { rbi_file.write(old_content) }

    it "trims RuboCop RBI file to only include allowlisted classes", :aggregate_failures do
      typecheck.trim_rubocop_rbi(path: rbi_file.to_s)
      new_content = rbi_file.read
      expect(new_content).to include("RuboCop::Config", "RuboCop::Cop::Base", "Parser::Source", "VERSION",
                                     "SOME_CONSTANT")
      expect(new_content).not_to include("SomeUnusedCop", "UnusedModule", "CompletelyUnrelated")
    end

    it "matches the allowlist against the constant names of a path rooted in an expression" do
      rooted_rbi_file = mktmpdir/"rubocop@x.x.x.rbi"
      rooted_rbi_file.write("class self::RuboCop::Config; end\nclass self::Unused; end\n")
      allow(Dir).to receive(:glob).and_return([rooted_rbi_file.to_s])

      typecheck.trim_rubocop_rbi(path: rooted_rbi_file.to_s)

      expect(rooted_rbi_file.read).to eq("class self::RuboCop::Config; end\n\n")
    end

    it "keeps a module whose name is a method call rather than a constant" do
      call_rbi_file = mktmpdir/"rubocop@x.x.x.rbi"
      call_rbi_file.write("module foo.Bar; end\nclass Unused; end\n")
      allow(Dir).to receive(:glob).and_return([call_rbi_file.to_s])

      typecheck.trim_rubocop_rbi(path: call_rbi_file.to_s)

      expect(call_rbi_file.read).to eq("module foo.Bar; end\n\n")
    end
  end

  describe ".watchmanconfig" do
    let(:repository) { HOMEBREW_LIBRARY_PATH/"../.." }
    let(:ignored_dirs) { JSON.parse((repository/".watchmanconfig").read).fetch("ignore_dirs") }

    it "lists every checked-in directory that is not typechecked" do
      typechecked_dirs = %w[Library Library/Homebrew .github]
      checked_in_dirs = Utils.safe_popen_read("git", "--git-dir", repository/".git", "ls-tree", "-d", "--name-only",
                                              "HEAD", "./", "Library/", ".github/").lines(chomp: true)

      expect(checked_in_dirs - typechecked_dirs - ignored_dirs).to be_empty
    end

    it "does not hide taps from their Watchman clients" do
      expect(ignored_dirs).not_to include("Library/Taps")
    end
  end

  describe "#run" do
    subject(:typecheck) { described_class.new(args) }

    let(:args) { [] }
    let(:invoked_arguments) { T.let([], T::Array[String]) }

    before do
      allow(Utils::GemSetup).to receive(:install_bundler_gems!)
      allow(typecheck).to receive(:system) do |*arguments|
        invoked_arguments.replace(arguments)
        true
      end
    end

    context "with --lsp" do
      let(:args) { ["--lsp"] }

      it "uses the repository root as its input directory" do
        typecheck.run

        expect(invoked_arguments).to include("--dir", "../..")
      end

      it "anchors config ignores to the repository root" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore=/Library/Homebrew/vendor/bundle")
      end

      it "ignores the directories listed in .watchmanconfig" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore", "/Cellar")
      end

      it "ignores taps" do
        typecheck.run

        expect(invoked_arguments).to include("--ignore", "/Library/Taps")
      end

      it "uses the watchman found on the original PATH" do
        watchman = mktmpdir/"watchman"
        FileUtils.touch watchman
        watchman.chmod 0755
        stub_const("ORIGINAL_PATHS", [watchman.dirname])

        typecheck.run

        expect(invoked_arguments).to array_including_cons("--watchman-path", watchman.to_s)
      end
    end

    context "with --fix" do
      let(:args) { ["--fix"] }

      it "autocorrects with the original parser" do
        typecheck.run

        expect(invoked_arguments).to include("--parser", "original")
      end
    end

    context "with a relative --file" do
      let(:args) { ["--file=Homebrew/global.rb"] }

      it "typechecks the file relative to the Library directory" do
        typecheck.run

        expect(invoked_arguments).to array_including_cons("--file", "../Homebrew/global.rb")
      end
    end

    context "with an absolute --dir" do
      let(:args) { ["--dir=/absolute/directory"] }

      it "typechecks the directory as given" do
        typecheck.run

        expect(invoked_arguments).to array_including_cons("--dir", "/absolute/directory")
      end
    end

    context "when Sorbet reports errors" do
      before { allow(typecheck).to receive(:system).and_return(false) }

      it "points to the typechecking documentation and fails", :aggregate_failures do
        expect { typecheck.run }
          .to output(%r{Check https://docs\.brew\.sh/Typechecking for more information}).to_stderr
        expect(Homebrew).to have_failed
      end
    end

    context "with --update" do
      let(:args) { ["--update"] }

      before do
        allow(Utils::GemSetup).to receive(:valid_gem_groups).and_return(["typecheck"])
        allow(SystemCommand).to receive(:safe_system)
        allow(Dir).to receive(:glob).and_return([])
      end

      it "regenerates the annotation, DSL and gem RBI files instead of typechecking", :aggregate_failures do
        expect(SystemCommand).to receive(:safe_system).with("bundle", "exec", "tapioca", "annotations").ordered
        expect(SystemCommand).to receive(:safe_system)
          .with("bundle", "exec", "tapioca", "dsl", args: [], env: { "HOMEBREW_SORBET_RUNTIME" => "1" })
          .ordered
        expect(SystemCommand).to receive(:safe_system).with("bundle", "exec", "tapioca", "gem", args: []).ordered

        typecheck.run

        expect(invoked_arguments).to be_empty
      end

      it "trims the regenerated RuboCop RBI file" do
        rbi_file = mktmpdir/"rubocop@x.x.x.rbi"
        FileUtils.cp TEST_FIXTURE_DIR/"rubocop@x.x.x.rbi", rbi_file
        allow(Dir).to receive(:glob)
          .with(HOMEBREW_LIBRARY_PATH/"sorbet/rbi/gems/rubocop@*.rbi")
          .and_return([rbi_file.to_s])

        typecheck.run

        expect(rbi_file.read).not_to include("SomeUnusedCop")
      end

      it "bumps typed sigils with the native Sorbet binary when passed --suggest-typed", :aggregate_failures do
        command = described_class.new(["--update", "--suggest-typed"])
        allow(Gem::Specification).to receive(:find_by_name)
          .with("sorbet-static")
          .and_return(instance_double(Gem::Specification, full_gem_path: "/gems/sorbet-static"))
        spoom_bump = %w[bundle exec spoom srb bump]
        sorbet = ["--sorbet", "/gems/sorbet-static/libexec/sorbet"]
        expect(command).to receive(:system).with(*spoom_bump, "--from", "false", "--to", "true", *sorbet).ordered
        expect(command).to receive(:system).with(*spoom_bump, "--from", "true", "--to", "strict", *sorbet).ordered

        command.run
      end
    end

    test_each_hash({
      "--dir=Homebrew" => "Cannot use `--dir` or `--file` when specifying a tap.",
      "--fix"          => "Cannot use `--fix` when specifying a tap.",
    }) do |option, message|
      it "rejects #{option} together with a tap" do
        expect { described_class.new([option, "homebrew/core"]).run }
          .to raise_error(UsageError, /#{Regexp.escape(message)}/)
      end
    end
  end
end
