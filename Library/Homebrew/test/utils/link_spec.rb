# typed: strict
# frozen_string_literal: true

require "utils/link"

RSpec.describe Utils::Link do
  describe "::link_manpages" do
    sig { returns(Pathname) }
    let(:manpage) { mktmpdir/"manpages/foo.1" }

    sig { returns(Pathname) }
    def linked_manpage = HOMEBREW_PREFIX/"share/man/man1/foo.1"

    before do
      manpage.dirname.mkpath
      FileUtils.touch manpage
      linked_manpage.dirname.mkpath
    end

    it "replaces a symlink that points somewhere else" do
      other_manpage = mktmpdir/"foo.1"
      FileUtils.touch other_manpage
      FileUtils.ln_s other_manpage, linked_manpage

      described_class.link_manpages(manpage.dirname.parent, "brew tap user/repo")

      expect(linked_manpage.realpath).to eq(manpage.realpath)
    end

    it "reports a file that is in the way without replacing it", :aggregate_failures do
      linked_manpage.write("existing")

      expect { described_class.link_manpages(manpage.dirname.parent, "brew tap user/repo") }
        .to output(<<~EOS).to_stderr
          Error: Could not link:
          #{linked_manpage}

          Delete these paths, then run:
            brew tap user/repo
        EOS
      expect(linked_manpage.read).to eq("existing")
    end
  end
end
