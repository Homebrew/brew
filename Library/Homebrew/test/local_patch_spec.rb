# typed: strict
# frozen_string_literal: true

require "formula"

RSpec.describe LocalPatch do
  describe "#contents" do
    it "reads a tap's patch for a formula whose path cannot be expanded" do
      tap = Tap.fetch("homebrew", "foo")
      tap.path.mkpath
      (tap.path/"foo.diff").write("patch contents")
      # `Pathname#expand_path` raises for the home directory of a user that does not exist.
      f = formula("foo", path: Pathname("~homebrew-missing-user/foo.rb"), tap:) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tar.gz"
        patch { file "foo.diff" }
      end

      expect(f.patchlist.grep(described_class).map(&:contents)).to eq(["patch contents"])
    end
  end
end
