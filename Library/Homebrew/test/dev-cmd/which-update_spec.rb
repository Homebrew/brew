# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/which-update"

RSpec.describe Homebrew::DevCmd::WhichUpdate do
  sig { returns(Pathname) }
  let(:path) { mktmpdir }

  it_behaves_like "parseable arguments"

  it "requires --pull-request when --repository is passed" do
    mktmpdir do |dir|
      database = dir/"executables.txt"

      expect { described_class.new(["--repository=Homebrew/homebrew-core", database.to_s]).run }
        .to raise_error(Homebrew::CLI::OptionConstraintError)
    end
  end

  context "with an invalid repository argument" do
    sig { returns(Pathname) }
    let(:database) { mktmpdir/"executables.txt" }

    it "rejects repositories with extra path segments", :aggregate_failures do
      expect(GitHub::API).not_to receive(:paginate_rest)
      expect do
        described_class.new([
          "--pull-request=123",
          "--repository=Homebrew/homebrew-core/extra",
          database.to_s,
        ]).run
      end.to raise_error(UsageError, %r{`--repository` must be in the form `owner/repo`\.})
    end

    it "requires a repository when passed --pull-request" do
      ENV.delete("GITHUB_REPOSITORY")

      expect { described_class.new(["--pull-request=123", database.to_s]).run }
        .to raise_error(UsageError, /`--repository` or `\$GITHUB_REPOSITORY` is required with `--pull-request`\./)
    end
  end

  context "with a summary file" do
    sig { params(removed_formulae: String).returns(String) }
    def summary_after_removing(removed_formulae)
      ENV.delete("GITHUB_OUTPUT")
      database = write_test_file(path/"executables.txt", "bar:oldbar\nfoo:foo\n")
      removed_formulae_file = write_test_file(path/"removed-formulae.txt", removed_formulae)
      summary_file = path/"summary.md"
      described_class.new(["--removed-formulae-file=#{removed_formulae_file}", "--summary-file=#{summary_file}",
                           database.to_s]).run
      summary_file.read
    end

    it "summarises an updated database" do
      expect(summary_after_removing("bar\n")).to eq <<~EOS
        ## Database Update Summary

        Updated command-not-found database.
      EOS
    end

    it "summarises an unchanged database" do
      expect(summary_after_removing("")).to eq <<~EOS
        ## Database Update Summary

        No changes
      EOS
    end
  end

  context "with a pull request that removes and renames formulae" do
    sig { returns(Homebrew::DevCmd::WhichUpdate) }
    subject(:command) do
      described_class.new([
        "--pull-request=123",
        "--repository=Homebrew/homebrew-core",
        database.to_s,
      ])
    end

    sig { returns(Homebrew::ExecutablesDB) }
    let(:db) { instance_double(Homebrew::ExecutablesDB, save!: nil) }

    sig { returns(Pathname) }
    def database = path/"executables.txt"

    before do
      write_test_file(database, "")
      allow(Homebrew::ExecutablesDB).to receive(:new).with(database.to_s).and_return(db)
      allow(GitHub::API).to receive(:paginate_rest) do |_url, &block|
        block.call [
          { "filename" => "Formula/new-formula.rb", "status" => "added" },
          { "filename" => "Formula/old-formula.rb", "status" => "removed" },
          {
            "filename"          => "Formula/renamed-new.rb",
            "previous_filename" => "Formula/renamed-old.rb",
            "status"            => "renamed",
          },
          { "filename" => ".github/workflows/tests.yml", "status" => "modified" },
        ]
      end
    end

    it "removes formulae from pull request files", :aggregate_failures do
      expect(db).to receive(:update!).with(bottle_json_dir: nil, removed_formulae: ["old-formula", "renamed-old"])
      expect(GitHub::API).to receive(:paginate_rest)
        .with(have_attributes(to_s: end_with("/repos/Homebrew/homebrew-core/pulls/123/files")))
      command.run
    end
  end

  context "with bottle JSON" do
    sig { returns(Pathname) }
    subject(:database) do
      write_test_file(path/"executables.txt", <<~EOS)
        bar(2.0.0):oldbar
        foo(1.0.0):foo oldfoo
        remove-me(3.0.0):remove-me
        untouched(4.0.0):untouched
      EOS
    end

    sig { returns(T::Array[String]) }
    let(:args) do
      removed_formulae = write_test_file(path/"removed-formulae.txt", "remove-me\n")
      ["--bottle-json-dir=#{bottle_json_dir}", "--removed-formulae-file=#{removed_formulae}", database.to_s]
    end

    sig { returns(Pathname) }
    def bottle_json_dir = path/"bottle-json"

    sig { returns(Pathname) }
    def github_output = path/"github-output.txt"

    before do
      write_test_file(bottle_json_dir/"invalid.bottle.json", "{")
      (bottle_json_dir/"foo.bottle.json").write <<~JSON
        {
          "foo": {
            "formula": {
              "name": "foo"
            },
            "bottle": {
              "tags": {
                "arm64_sonoma": {
                  "path_exec_files": ["bin/foo", "sbin/food"]
                }
              }
            }
          }
        }
      JSON
    end

    it "updates versionless formula entries from bottle JSON", :aggregate_failures, :integration_test do
      expect { brew "which-update", *args, "GITHUB_OUTPUT" => github_output.to_s }
        .to be_a_success.and output("Removed remove-me\n").to_stdout
      expect(database.read).to eq <<~EOS
        bar:oldbar
        foo:foo food
        untouched:untouched
      EOS
      expect(github_output.read).to eq "updated=true\n"
    end
  end
end
