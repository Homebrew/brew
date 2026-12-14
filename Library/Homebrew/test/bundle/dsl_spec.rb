# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dsl"

RSpec.describe Homebrew::Bundle::Dsl do
  def dsl_from_string(string)
    Homebrew::Bundle::Dsl.new(StringIO.new(string))
  end

  context "with a DSL example" do
    subject(:dsl) do
      dsl_from_string <<~RUBY
        # frozen_string_literal: true
        cask_args appdir: '/Applications'
        tap 'homebrew/cask'
        tap 'telemachus/brew', 'https://telemachus@bitbucket.org/telemachus/brew.git'
        tap 'auto/update', 'https://bitbucket.org/auto/update.git'
        brew 'imagemagick'
        brew 'mysql@5.6', restart_service: true, link: true, conflicts_with: ['mysql']
        brew 'emacs', args: ['with-cocoa', 'with-gnutls'], link: :overwrite
        cask 'google-chrome'
        cask 'java' unless system '/usr/libexec/java_home --failfast'
        cask 'firefox', args: { appdir: '~/my-apps/Applications' }
        mas '1Password', id: 443987910
        vscode 'GitHub.codespaces'
        winget 'PowerToys', id: 'XP89DCGQ3K6VLD', source: 'msstore'
        go 'github.com/charmbracelet/crush'
        cargo 'ripgrep'
        uv 'mkdocs', with: ['mkdocs-material<10']
      RUBY
    end

    before do
      allow_any_instance_of(described_class).to receive(:system)
        .with("/usr/libexec/java_home --failfast")
        .and_return(false)
    end

    it "keeps the global cask arguments and ordered entries with their options" do
      # Keep in sync with the README
      expect(dsl).to have_attributes(
        cask_arguments: { appdir: "/Applications" },
        entries:        [
          have_attributes(name: "homebrew/cask"),
          have_attributes(name:    "telemachus/brew",
                          options: { clone_target: "https://telemachus@bitbucket.org/telemachus/brew.git" }),
          have_attributes(name: "auto/update", options: { clone_target: "https://bitbucket.org/auto/update.git" }),
          have_attributes(name: "imagemagick"),
          have_attributes(
            name:    "mysql@5.6",
            options: { restart_service: true, link: true, conflicts_with: ["mysql"] },
          ),
          have_attributes(name: "emacs", options: { args: ["with-cocoa", "with-gnutls"], link: :overwrite }),
          have_attributes(name: "google-chrome"),
          have_attributes(name: "java"),
          have_attributes(name:    "firefox",
                          options: { args:      { appdir: "~/my-apps/Applications" },
                                     full_name: "firefox" }),
          have_attributes(name: "1Password", options: { id: 443_987_910 }),
          have_attributes(name: "GitHub.codespaces"),
          have_attributes(name: "PowerToys", options: { id: "XP89DCGQ3K6VLD", source: "msstore" }),
          have_attributes(name: "github.com/charmbracelet/crush"),
          have_attributes(name: "ripgrep"),
          have_attributes(name: "mkdocs", options: { with: ["mkdocs-material<10"] }),
        ],
      )
    end
  end

  context "with tap entries" do
    it "processes trusted options without a clone target" do
      dsl = dsl_from_string 'tap "thirdparty/tap", trusted: true'
      expect(dsl.entries[0].options).to eql(clone_target: nil, trusted: true)
    end
  end

  context "with multiple cask_args" do
    subject(:dsl) do
      dsl_from_string <<~RUBY
        cask_args appdir: '/global-apps'
        cask_args require_sha: true
        cask_args appdir: '~/my-apps'
      RUBY
    end

    it "merges the arguments" do
      expect(dsl.cask_arguments).to eql(appdir: "~/my-apps", require_sha: true)
    end
  end

  context "with flatpak entries" do
    it "processes flatpak without options" do
      dsl = dsl_from_string 'flatpak "org.gnome.Calculator"'
      expect([dsl.entries[0].name, dsl.entries[0].options[:remote]]).to eql(["org.gnome.Calculator", "flathub"])
    end

    it "processes flatpak with remote option" do
      dsl = dsl_from_string 'flatpak "com.custom.App", remote: "custom-repo"'
      expect([dsl.entries[0].name, dsl.entries[0].options[:remote]]).to eql(["com.custom.App", "custom-repo"])
    end

    it "processes flatpak with explicit flathub remote" do
      dsl = dsl_from_string 'flatpak "org.gnome.Calculator", remote: "flathub"'
      expect([dsl.entries[0].name, dsl.entries[0].options[:remote]]).to eql(["org.gnome.Calculator", "flathub"])
    end

    it "processes flatpak with URL remote" do
      dsl = dsl_from_string 'flatpak "org.godotengine.Godot", remote: "https://dl.flathub.org/beta-repo/"'
      expect([dsl.entries[0].name, dsl.entries[0].options[:remote]])
        .to eql(["org.godotengine.Godot", "https://dl.flathub.org/beta-repo/"])
    end
  end

  context "with extension entries" do
    it "accepts positional option hashes for extensions" do
      dsl = dsl_from_string 'uv "mkdocs", { with: ["mkdocs-material<10"] }'
      expect(dsl.entries[0]).to have_attributes(name: eql("mkdocs"), options: eql({ with: ["mkdocs-material<10"] }))
    end

    it "accepts a uv source option" do
      dsl = dsl_from_string 'uv "ruff", source: "git+https://github.com/astral-sh/ruff.git"'
      expect(dsl.entries[0].options).to eql(source: "git+https://github.com/astral-sh/ruff.git")
    end
  end

  context "with invalid input" do
    it "handles completely invalid code" do
      expect { dsl_from_string "abcdef" }.to raise_error(RuntimeError)
    end

    it "handles valid commands but with invalid options", :aggregate_failures do
      expect { dsl_from_string "brew 1" }.to raise_error(RuntimeError)
      expect { dsl_from_string "cask 1" }.to raise_error(RuntimeError)
      expect { dsl_from_string "tap 1" }.to raise_error(RuntimeError)
      expect { dsl_from_string "cask_args ''" }.to raise_error(RuntimeError)
    end

    it "errors on bad options", :aggregate_failures do
      expect { dsl_from_string "brew 'foo', ['bad_option']" }.to raise_error(RuntimeError)
      expect { dsl_from_string "cask 'foo', ['bad_option']" }.to raise_error(RuntimeError)
      expect { dsl_from_string "tap 'foo', ['bad_clone_target']" }.to raise_error(RuntimeError)
      expect { dsl_from_string "flatpak 'foo', ['bad_option']" }.to raise_error(RuntimeError)
    end

    it "errors on unknown go options" do
      expect do
        dsl_from_string 'go "github.com/charmbracelet/crush", with: ["github.com/charmbracelet/gum"]'
      end.to raise_error(RuntimeError, /unknown options\(\[:with\]\) for go/)
    end

    it "errors on invalid uv with options", :aggregate_failures do
      expect do
        dsl_from_string 'uv "mkdocs", with: "mkdocs-material<10"'
      end.to raise_error(RuntimeError, /options\[:with\].*Array of String objects/)
      expect do
        dsl_from_string 'uv "mkdocs", with: [1]'
      end.to raise_error(RuntimeError, /options\[:with\].*Array of String objects/)
      expect do
        dsl_from_string 'uv "mkdocs", with: false'
      end.to raise_error(RuntimeError, /options\[:with\].*Array of String objects/)
    end

    it "errors on invalid uv source options", :aggregate_failures do
      expect do
        dsl_from_string 'uv "ruff", source: 123'
      end.to raise_error(RuntimeError, /options\[:source\].*String object/)
      expect do
        dsl_from_string 'uv "ruff", branch: "main"'
      end.to raise_error(RuntimeError, /unknown options\(\[:branch\]\) for uv/)
    end

    it "errors on invalid winget options", :aggregate_failures do
      expect do
        dsl_from_string 'winget "PowerToys", id: 123'
      end.to raise_error(RuntimeError, /options\[:id\].*String object/)
      expect do
        dsl_from_string 'winget "PowerToys", source: "chocolatey"'
      end.to raise_error(RuntimeError, /options\[:source\].*one of/)
      expect do
        dsl_from_string 'winget "PowerToys", interactive: true'
      end.to raise_error(RuntimeError, /unknown options\(\[:interactive\]\) for winget/)
      expect do
        dsl_from_string 'winget "PowerToys", elevated: true'
      end.to raise_error(RuntimeError, /unknown options\(\[:elevated\]\) for winget/)
    end
  end

  test_each([
    ["homebrew/homebrew/foo", "foo"],
    ["homebrew/homebrew-bar/foo", "homebrew/bar/foo"],
    ["homebrew/bar/foo", "homebrew/bar/foo"],
    ["foo", "foo"],
  ]) do |input, expected|
    it ".sanitize_brew_name for #{input.inspect}" do
      expect(described_class.sanitize_brew_name(input)).to eql(expected)
    end
  end

  test_each([
    ["homebrew/homebrew-foo", "homebrew/foo"],
    ["homebrew/foo", "homebrew/foo"],
  ]) do |input, expected|
    it ".sanitize_tap_name for #{input.inspect}" do
      expect(described_class.sanitize_tap_name(input)).to eql(expected)
    end
  end

  test_each(["homebrew/homebrew/foo,bar", "user/homebrew-repo/foo,bar", "user/homebrew-repo/foo\nbar"]) do |name|
    it "does not normalise an invalid package name in #{name}" do
      expect(described_class.sanitize_brew_name(name)).to eq(name)
    end
  end

  it "normalises formula references with dots in their tap names" do
    expect(described_class.sanitize_brew_name("user.name/homebrew-repo.name/foo")).to eq("user.name/repo.name/foo")
  end

  it "normalises tap names with dots" do
    expect(described_class.sanitize_tap_name("user.name/homebrew-repo.name")).to eq("user.name/repo.name")
  end

  it "only removes homebrew- at the start of the repository name" do
    expect(described_class.sanitize_brew_name("user/my-homebrew-repo/foo")).to eq("user/my-homebrew-repo/foo")
  end

  test_each([
    ["homebrew/cask-versions/adoptopenjdk8", "adoptopenjdk8"],
    ["adoptopenjdk8", "adoptopenjdk8"],
  ]) do |input, expected|
    it ".sanitize_cask_name for #{input.inspect}" do
      expect(described_class.sanitize_cask_name(input)).to eql(expected)
    end
  end
end
