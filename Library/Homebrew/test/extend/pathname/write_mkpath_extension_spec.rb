# typed: true
# frozen_string_literal: true

require "extend/pathname/write_mkpath_extension"

# Use a copy of Pathname with the WriteMkpathExtension prepended to avoid affecting the original class for all tests
class PathnameCopy < Pathname
  PathnameCopy.prepend WriteMkpathExtension
end

RSpec.describe WriteMkpathExtension do
  let(:file_content) { "sample contents" }

  context "if they do not exist" do
    let(:file) do
      tmpdir = mktmpdir
      PathnameCopy.new(tmpdir/"foo/bar/baz.txt")
    end

    it "creates parent directories", :aggregate_failures do
      expect(file.dirname).not_to exist
      file.write(file_content)
      expect(file).to exist
      expect(file.read).to eq(file_content)
    end
  end

  it "raises if file exists and not in append mode or with offset" do
    mktmpdir do |tmpdir|
      file = PathnameCopy.new(tmpdir/"file.txt")
      file.write(file_content)
      expect { file.write("new content") }.to raise_error(RuntimeError, /Will not overwrite/)
    end
  end

  it "allows overwrite if offset is provided", :aggregate_failures do
    tmpdir = mktmpdir
    file = PathnameCopy.new(tmpdir/"file.txt")
    file.write(file_content)
    expect { file.write("change", 0) }.not_to raise_error
    expect(file.read).to eq("change contents")
  end

  it "allows append mode ('a')", :aggregate_failures do
    tmpdir = mktmpdir
    file = PathnameCopy.new(tmpdir/"file.txt")
    file.write(file_content)
    expect { file.write(" appended", mode: "a") }.not_to raise_error
    expect(file.read).to eq("#{file_content} appended")
  end

  it "allows append mode ('a+')", :aggregate_failures do
    tmpdir = mktmpdir
    file = PathnameCopy.new(tmpdir/"file.txt")
    file.write(file_content)
    expect { file.write(" again", mode: "a+") }.not_to raise_error
    expect(file.read).to include("again")
  end
end
