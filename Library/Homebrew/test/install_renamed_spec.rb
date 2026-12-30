# typed: strict
# frozen_string_literal: true

require "install_renamed"

RSpec.describe InstallRenamed do
  describe "#cp_path_sub" do
    it "copies a file next to a different existing file with a `.default` suffix", :aggregate_failures do
      Homebrew.raise_deprecation_exceptions = false
      source = mktmpdir
      destination = mktmpdir
      write_test_file(destination/"foo.conf", "old")
      file = write_test_file(source/"foo.conf", "new").extend(described_class)

      expect { file.cp_path_sub(source, destination) }
        .to output(/Calling Pathname#cp_path_sub is deprecated/).to_stderr
      expect((destination/"foo.conf.default").read).to eq "new"
    end
  end

  describe "::destination_for" do
    it "replaces an untouched config when the new bottled default is a symlink" do
      old_default = write_test_file(HOMEBREW_CELLAR/"foo/1.0/.bottle/etc/foo.conf", "v1")
      dst = write_test_file(mktmpdir/"foo.conf", old_default.read)
      src = HOMEBREW_CELLAR/"foo/2.0/.bottle/etc/foo.conf"
      FileUtils.ln_s write_test_file(src.dirname/"foo.conf.new", "v2"), src

      expect(described_class.destination_for(src, dst)).to eq dst
    end
  end
end
