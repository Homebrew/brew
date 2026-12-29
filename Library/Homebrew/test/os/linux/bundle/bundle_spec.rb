# typed: strict
# frozen_string_literal: true

require "bundle"
require "extend/ENV"

RSpec.describe Homebrew::Bundle, :no_api do
  describe "::prepend_pkgconf_path_if_needed!" do
    sig { returns(Formula) }
    let(:pkgconf) { formula("pkgconf", url: "https://brew.sh/pkgconf-2.5.1.tar.gz") }

    before do
      stub_formula_loader pkgconf
      ENV.extend(Superenv)
      ENV["PATH"] = "/usr/bin:/bin"
    end

    it "puts an installed pkgconf first in PATH" do
      pkgconf.prefix.mkpath
      FileUtils.touch pkgconf.prefix/AbstractTab::FILENAME

      described_class.prepend_pkgconf_path_if_needed!

      expect(ENV.fetch("PATH")).to eq("#{pkgconf.opt_bin}:/usr/bin:/bin")
    end

    it "leaves PATH alone when pkgconf is not installed" do
      described_class.prepend_pkgconf_path_if_needed!

      expect(ENV.fetch("PATH")).to eq("/usr/bin:/bin")
    end
  end
end
