# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dumper"
require "bundle/brew_services"
require "cask"

RSpec.describe Homebrew::Bundle::Dumper do
  subject(:dumper) { described_class }

  before do
    ENV["HOMEBREW_BUNDLE_FILE"] = ""

    allow(Homebrew::Bundle).to receive(:cask_installed?).and_return(true)
    allow(Homebrew::Bundle::MacAppStore).to receive(:package_manager_executable).and_return(nil)
    allow(Homebrew::Bundle::Winget).to receive(:package_manager_executable).and_return(nil)
    allow(Homebrew::Bundle::VscodeExtension).to receive(:package_manager_executable).and_return(nil)
    Homebrew::Bundle::Brew.reset!
    Homebrew::Bundle::Tap.reset!
    Homebrew::Bundle::Cask.reset!
    Homebrew::Bundle::MacAppStore.reset!
    Homebrew::Bundle::Winget.reset!
    Homebrew::Bundle::VscodeExtension.reset!
    Homebrew::Bundle::Go.reset!
    Homebrew::Bundle::Cargo.reset!
    Homebrew::Bundle::Uv.reset!
    Homebrew::Bundle::Brew::Services.reset!

    chrome     = instance_double(Cask::Cask,
                                 full_name: "google-chrome",
                                 to_s:      "google-chrome",
                                 pinned?:   false,
                                 config:    nil)
    java       = instance_double(Cask::Cask,
                                 full_name: "java",
                                 to_s:      "java",
                                 pinned?:   false,
                                 config:    nil)
    iterm2beta = instance_double(Cask::Cask,
                                 full_name: "homebrew/cask-versions/iterm2-beta",
                                 to_s:      "iterm2-beta",
                                 pinned?:   false,
                                 config:    nil)

    allow(Cask::Caskroom).to receive(:casks).and_return([chrome, java, iterm2beta])
    allow(Homebrew::Bundle::Go).to receive(:package_manager_executable).and_return(nil)
    allow(Homebrew::Bundle::Cargo).to receive(:package_manager_executable).and_return(nil)
    allow(Homebrew::Bundle::Uv).to receive(:package_manager_executable).and_return(nil)
    allow(Tap).to receive(:select).and_return([])
  end

  # `Tap.taps` and `Cask.casks` memoise the stubbed doubles, which must not outlive the example.
  after do
    Homebrew::Bundle::Tap.reset!
    Homebrew::Bundle::Cask.reset!
  end

  it "generates output" do
    expect(dumper.build_brewfile(
             describe: false, no_restart: false, formulae: true, taps: true, casks: true,
             extension_types: { mas: true, vscode: true, cargo: true, flatpak: false, go: true, uv: true }
           )).to eql("cask \"google-chrome\"\ncask \"java\"\ncask \"homebrew/cask-versions/iterm2-beta\"\n")
  end

  context "with tap trust entries missing from the dumped formulae" do
    before do
      tap = instance_double(Tap, name: "thirdparty/tap", custom_remote?: false, remote: nil)
      allow(tap).to receive(:matches_reference?) { |reference| reference == "thirdparty/tap" }
      allow(Tap).to receive(:select).and_return([tap])
      allow(Homebrew::Bundle::Brew).to receive(:formulae).and_return([
        {
          args:                  [],
          full_name:             "thirdparty/tap/requested",
          installed_on_request?: true,
          link?:                 nil,
        },
        {
          args:                  [],
          full_name:             "thirdparty/tap/dependency",
          installed_on_request?: false,
          link?:                 nil,
        },
      ])
      allow(Homebrew::Bundle::Brew::Services).to receive(:started?).and_return(false)
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:tap).and_return([])
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:formula)
                                                         .and_return(%w[
                                                           thirdparty/tap/dependency
                                                           thirdparty/tap/requested
                                                         ])
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:cask).and_return([])
      allow(Homebrew::Trust).to receive(:trusted_entries).with(:command).and_return([])
    end

    it "dumps the trust entries" do
      expect(dumper.build_brewfile(
               describe: false, no_restart: false, formulae: true, taps: true, casks: false,
               extension_types: {}
             )).to eql(<<~BREWFILE)
               tap "thirdparty/tap", trusted: { formulae: ["dependency"] }
               brew "thirdparty/tap/requested", trusted: true
             BREWFILE
    end
  end

  describe ".write_file" do
    let(:file) { mktmpdir/"Brewfile" }

    it "preserves the original Brewfile if replacement fails", :aggregate_failures do
      file.write("original")
      allow(File).to receive(:rename).and_raise(Errno::ENOSPC)

      expect { dumper.write_file(file, "replacement") }.to raise_error(Errno::ENOSPC)
      expect(file.read).to eq("original")
    end

    it "updates a symlink target and preserves its permissions", :aggregate_failures do
      target = file.dirname/"target"
      target.write("original")
      target.chmod(0600)
      file.make_symlink(target.basename)

      dumper.write_file(file, "replacement")

      expect(file).to be_a_symlink
      expect(target.read).to eq("replacement")
      expect(target.stat.mode & 0777).to eq(0600)
    end

    it "updates all hard links to the Brewfile" do
      file.write("original")
      link = file.dirname/"link"
      File.link(file, link)

      dumper.write_file(file, "replacement")

      expect(link.read).to eq("replacement")
    end
  end

  it "determines the brewfile correctly" do
    expect(dumper.brewfile_path).to eql(Pathname.new(Dir.pwd).join("Brewfile"))
  end

  context "with legacy extensions" do
    before do
      allow(Homebrew::Bundle::Winget).to receive(:dump)
        .and_return('winget "PowerToys", id: "XP89DCGQ3K6VLD", source: "msstore"')
      allow(Homebrew::Bundle::Go).to receive(:dump).and_return('go "github.com/charmbracelet/crush"')
      allow(Homebrew::Bundle::Cargo).to receive(:dump).and_return('cargo "ripgrep"')
      allow(Homebrew::Bundle::Uv).to receive(:dump).and_return('uv "mkdocs"')
      allow(Homebrew::Bundle::Flatpak).to receive(:dump).and_return('flatpak "org.gnome.Calculator"')
    end

    it "preserves the dump order" do
      expect(dumper.build_brewfile(
               describe: false, no_restart: false, formulae: false, taps: false, casks: false,
               extension_types: { mas: false, winget: true, vscode: false, cargo: true, flatpak: true, go: true,
                                  uv: true }
             )).to eql(<<~BREWFILE)
               go "github.com/charmbracelet/crush"
               cargo "ripgrep"
               uv "mkdocs"
               flatpak "org.gnome.Calculator"
               winget "PowerToys", id: "XP89DCGQ3K6VLD", source: "msstore"
             BREWFILE
    end
  end
end
