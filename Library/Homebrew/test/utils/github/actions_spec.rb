# typed: true
# frozen_string_literal: true

require "utils/github/actions"

RSpec.describe GitHub::Actions do
  describe "::without_workflow_commands" do
    it "stops workflow commands in the block's output on GitHub Actions" do
      allow(described_class).to receive(:env_set?).and_return(true)

      expect { described_class.without_workflow_commands { $stdout.puts "::add-mask::secret" } }
        .to output(/\A::stop-commands::(\h{32})\n::add-mask::secret\n::\1::\n\z/).to_stdout
    end

    it "prints the block's output unchanged outside GitHub Actions" do
      allow(described_class).to receive(:env_set?).and_return(false)

      expect { described_class.without_workflow_commands { $stdout.puts "::add-mask::secret" } }
        .to output("::add-mask::secret\n").to_stdout
    end
  end

  describe "::puts_annotation_if_env_set!" do
    it "prints notices to standard output on GitHub Actions outside tests" do
      ENV.delete("HOMEBREW_TESTS")
      ENV["GITHUB_ACTIONS"] = "true"

      expect { described_class.puts_annotation_if_env_set!(:notice, "lorem ipsum") }
        .to output("::notice::lorem ipsum\n").to_stdout
    end
  end

  describe GitHub::Actions::Annotation do
    let(:message) { "lorem ipsum" }

    describe "#relevant?" do
      it "is relevant without a file" do
        expect(described_class.new(:warning, message).relevant?).to be(true)
      end

      it "is only relevant for a file inside the workspace" do
        workspace = mktmpdir
        ENV["GITHUB_WORKSPACE"] = workspace.to_s
        inside_and_outside = [workspace/"file.txt", mktmpdir/"file.txt"].each { |file| FileUtils.touch file }

        expect(inside_and_outside.map { |file| described_class.new(:warning, message, file:).relevant? })
          .to eq([true, false])
      end
    end

    describe "#new" do
      it "fails when the type is wrong" do
        expect do
          described_class.new(:fatal, message, file: "file.txt")
        end.to raise_error(ArgumentError)
      end
    end

    describe "#to_s" do
      it "escapes newlines" do
        annotation = described_class.new(:warning, <<~EOS, file: "file.txt")
          lorem
          ipsum
        EOS

        expect(annotation.to_s).to eq "::warning file=file.txt::lorem%0Aipsum%0A"
      end

      it "allows specifying the file" do
        annotation = described_class.new(:warning, "lorem ipsum", file: "file.txt")

        expect(annotation.to_s).to eq "::warning file=file.txt::lorem ipsum"
      end

      it "allows specifying the title" do
        annotation = described_class.new(:warning, "lorem ipsum", file: "file.txt", title: "foo")

        expect(annotation.to_s).to eq "::warning file=file.txt,title=foo::lorem ipsum"
      end

      it "escapes property delimiters" do
        annotation = described_class.new(:warning, "lorem ipsum", file: "foo,bar.txt", title: "foo::bar:")

        expect(annotation.to_s).to eq "::warning file=foo%2Cbar.txt,title=foo%3A%3Abar%3A::lorem ipsum"
      end

      it "allows specifying the file and line" do
        annotation = described_class.new(:error, "lorem ipsum", file: "file.txt", line: 3)

        expect(annotation.to_s).to eq "::error file=file.txt,line=3::lorem ipsum"
      end

      it "allows specifying the file, line and column" do
        annotation = described_class.new(:error, "lorem ipsum", file: "file.txt", line: 3, column: 18)

        expect(annotation.to_s).to eq "::error file=file.txt,line=3,col=18::lorem ipsum"
      end
    end
  end
end
