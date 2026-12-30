# typed: true
# frozen_string_literal: true

require "bundle"
require "bundle/dsl"
require "bundle/shared_examples/inventory"
require "bundle/shared_examples/upgradable_extension"
require "bundle/extensions/cargo"

RSpec.describe Homebrew::Bundle::Cargo do
  def expect_cargo_environment(check_path: false)
    expect(ENV.fetch("CARGO_HOME", nil)).to eq("~/.cargo")
    expect(ENV.fetch("CARGO_INSTALL_ROOT", nil)).to eq("~/.cargo/bin")
    expect(ENV.fetch("RUSTUP_HOME", nil)).to eq("~/.rustup")
    expect(ENV.fetch("PATH", "")).to start_with("/tmp/rust/bin:") if check_path
  end

  let(:inventory_output) { "example-tool v1.0\n    example-tool\n" }
  let(:inventory_records) { [{ name: "example-tool", source: nil }] }

  around do |example|
    with_env({
      "HOMEBREW_CARGO_HOME"         => "~/.cargo",
      "HOMEBREW_CARGO_INSTALL_ROOT" => "~/.cargo/bin",
      "HOMEBREW_RUSTUP_HOME"        => "~/.rustup",
      "CARGO_HOME"                  => nil,
      "CARGO_INSTALL_ROOT"          => nil,
      "RUSTUP_HOME"                 => nil,
    }) do
      example.run
    end
  end

  it_behaves_like "a checked package inventory", stderr_forwarded: true
  it_behaves_like "a checked inventory", :installed_packages, stderr_forwarded: true

  def stub_cargo_list(output)
    allow(described_class).to receive(:command_output)
      .with(Pathname("cargo"), args: ["install", "--list"], print_stderr: true)
      .and_return(output)
  end

  describe ".package_outdated?" do
    before do
      described_class.reset!
      allow(described_class).to receive(:package_manager_executable).and_return(Pathname("cargo"))
      stub_cargo_list("example-tool v1.0.0:\n    example-tool\n")
      allow(SystemCommand).to receive(:run)
        .with(Pathname("cargo"), args: ["search", "--limit", "1", "--color=never", "--", "example-tool"],
                                 chdir: HOMEBREW_TEMP, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, success?: false))
      allow(SystemCommand).to receive(:run!)
        .with(Pathname("cargo"), args: ["info", "--color=never", "example-tool"],
                                 chdir: HOMEBREW_TEMP, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "example-tool\nversion: 1.1.0\n"))
    end

    it "compares the installed and registry versions" do
      expect(described_class.package_outdated?("example-tool")).to be(true)
    end

    it "checks an exact registry search result without fetching the crate", :aggregate_failures do
      allow(SystemCommand).to receive(:run).and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: "example-tool = \"1.1.0\" # A tool\n"),
      )
      expect(SystemCommand).not_to receive(:run!)
      expect(described_class.package_outdated?("example-tool")).to be(true)
    end

    it "falls back when the registry returns a similarly named crate" do
      allow(SystemCommand).to receive(:run).and_return(
        instance_double(SystemCommand::Result, success?: true, stdout: "example-tool-extra = \"0.1.0\"\n"),
      )
      expect(described_class.package_outdated?("example-tool")).to be(true)
    end

    test_each([nil, "https://example.com/tool?branch=next"]) do |source|
      context "when the lookup fails for source #{source.inspect}" do
        before do
          if source
            stub_cargo_list("example-tool v1.0.0 (#{source}#12345678):\n")
            allow(SystemCommand).to receive(:run!)
              .with("git", args: ["ls-remote", "--exit-code", "https://example.com/tool", "refs/heads/next"],
                           env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
              .and_raise(ErrorDuringExecution.new(["git", "ls-remote"], status: 2, output: []))
          else
            allow(SystemCommand).to receive(:run!)
              .with(Pathname("cargo"), args: ["info", "--color=never", "example-tool"],
                                       chdir: HOMEBREW_TEMP, print_stderr: false)
              .and_raise(ErrorDuringExecution.new(["cargo", "info"], status: 1, output: []))
          end
        end

        it "accepts the installed package in a full check" do
          expect(described_class.check([described_class.entry("example-tool", source:)]))
            .to be_empty
        end

        it "accepts the installed package in an early-exit check" do
          expect(described_class.check([described_class.entry("example-tool", source:)], exit_on_first_error: true))
            .to be_empty
        end

        it "skips upgrading the installed package" do
          expect(described_class.preinstall!("example-tool", source:)).to be(false)
        end

        it "warns that the installed version is being used" do
          expect { described_class.package_outdated?("example-tool", source:) }
            .to output(/Unable to check example-tool for upgrades.*Using the installed version.*(?:cargo|git)/m)
            .to_stderr
        end
      end
    end

    it "does not query the registry for a crate installed from a local path" do
      stub_cargo_list("example-tool v1.0.0 (/tmp/example-tool):\n    example-tool\n")
      expect(SystemCommand).not_to receive(:run!)
      described_class.package_outdated?("example-tool")
    end

    it "does not replace a local crate with a newer registry crate" do
      stub_cargo_list("example-tool v1.0.0 (/tmp/example-tool):\n    example-tool\n")
      expect(described_class.preinstall!("example-tool")).to be(false)
    end

    it "does not downgrade a newer installed version" do
      stub_cargo_list("example-tool v1.2.0:\n    example-tool\n")
      expect(described_class.package_outdated?("example-tool")).to be(false)
    end

    it "uses the latest version when cargo info finds a workspace dependency" do
      allow(SystemCommand).to receive(:run!)
        .with(Pathname("cargo"), args: ["info", "--color=never", "example-tool"],
                                 chdir: HOMEBREW_TEMP, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "example-tool\nversion: 1.0.0 (latest 1.1.0)\n"))
      expect(described_class.package_outdated?("example-tool")).to be(true)
    end

    it "rejects invalid registry version output" do
      allow(SystemCommand).to receive(:run!)
        .with(Pathname("cargo"), args: ["info", "--color=never", "example-tool"],
                                 chdir: HOMEBREW_TEMP, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: ""))
      expect { described_class.package_outdated?("example-tool") }
        .to raise_error(RuntimeError, /Invalid Cargo version/)
    end

    it "checks Git branches even when the crate version is unchanged" do
      ENV["GIT_TERMINAL_PROMPT"] = "1"
      stub_cargo_list("example-tool v1.0.0 (https://example.com/tool?branch=next#12345678):\n")
      allow(SystemCommand).to receive(:run!)
        .with("git", args: ["ls-remote", "--exit-code", "https://example.com/tool", "refs/heads/next"],
                     env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "abcdef1234567890\trefs/heads/next\n"))
      expect(described_class.package_outdated?("example-tool", source: "https://example.com/tool?branch=next"))
        .to be(true)
    end

    it "checks symbolic Git revisions" do
      stub_cargo_list("example-tool v1.0.0 (https://example.com/tool?rev=next#12345678):\n")
      allow(SystemCommand).to receive(:run!)
        .with("git", args: ["ls-remote", "--exit-code", "https://example.com/tool",
                            "next", "refs/heads/next", "refs/tags/next", "refs/tags/next^{}"],
                     env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "abcdef1234567890\trefs/heads/next\n"))
      expect(described_class.package_outdated?("example-tool", source: "https://example.com/tool?rev=next"))
        .to be(true)
    end

    it "compares annotated tags using their peeled commit" do
      stub_cargo_list("example-tool v1.0.0 (https://example.com/tool?tag=v1#12345678):\n")
      allow(SystemCommand).to receive(:run!)
        .with("git", args: ["ls-remote", "--exit-code", "https://example.com/tool", "refs/tags/v1",
                            "refs/tags/v1^{}"], env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result,
                                    stdout: "abcdef1234567890\trefs/tags/v1\n1234567890abcdef\trefs/tags/v1^{}\n"))
      expect(described_class.package_outdated?("example-tool", source: "https://example.com/tool?tag=v1"))
        .to be(false)
    end

    it "checks the default branch when no reference was specified" do
      stub_cargo_list("example-tool v1.0.0 (https://example.com/tool#12345678):\n")
      allow(SystemCommand).to receive(:run!)
        .with("git", args: ["ls-remote", "--exit-code", "https://example.com/tool", "HEAD"],
                     env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "abcdef1234567890\tHEAD\n"))
      expect(described_class.package_outdated?("example-tool", source: "https://example.com/tool")).to be(true)
    end

    it "does not update a pinned Git revision" do
      expect(described_class).not_to receive(:command_output)
      described_class.package_outdated?("example-tool", source: "https://example.com/tool?rev=12345678")
    end
  end

  describe ".package_outdated? for a Git install without a recorded revision" do
    before do
      described_class.reset!
      allow(described_class).to receive(:package_manager_executable).and_return(Pathname("cargo"))
      allow(SystemCommand).to receive(:run!)
        .with(Pathname("cargo"), args: ["install", "--list"], print_stderr: true)
        .and_return(instance_double(SystemCommand::Result, stdout: "example-tool v1.0.0 (https://example.com/tool):\n"))
      allow(SystemCommand).to receive(:run!)
        .with("git", args: ["ls-remote", "--exit-code", "https://example.com/tool", "HEAD"],
                     env: { "GIT_TERMINAL_PROMPT" => "0" }, print_stderr: false)
        .and_return(instance_double(SystemCommand::Result, stdout: "abcdef1234567890\tHEAD\n"))
    end

    it "raises instead of guessing" do
      expect { described_class.package_outdated?("example-tool", source: "https://example.com/tool") }
        .to raise_error(RuntimeError, "Missing Cargo Git revision for example-tool")
    end
  end

  describe "upgrades" do
    it_behaves_like "an upgradable extension", "example-tool"

    it "upgrades an installed package using the package manager" do
      allow(described_class).to receive_messages(package_manager_executable: Pathname("cargo"),
                                                 package_installed?: true, packages: [], installed_packages: [])
      expect(Homebrew::Bundle).to receive(:system).with("cargo", "install", "--locked", "example-tool",
                                                        verbose: false).and_return(true)
      described_class.install!("example-tool")
    end
  end

  describe "entries" do
    it "accepts a source option" do
      entry = described_class.entry("source-tool", source: "ssh://git@example.com/tools/example-repo.git")
      expect(entry).to have_attributes(
        name:    eql("source-tool"),
        options: eql({ source: "ssh://git@example.com/tools/example-repo.git" }),
      )
    end

    it "accepts a source that selects a git reference" do
      entry = described_class.entry("source-tool", source: "ssh://git@example.com/tools/example-repo.git?branch=next")
      expect(entry.options).to eql({ source: "ssh://git@example.com/tools/example-repo.git?branch=next" })
    end

    it "stores no options when no source is given" do
      expect(described_class.entry("third-tool").options).to be_empty
    end

    it "rejects a non-String source" do
      expect { described_class.entry("source-tool", source: ["ssh://git@example.com/tools/example-repo.git"]) }
        .to raise_error(RuntimeError, /options\[:source\]/)
    end

    it "rejects a source that is not a git URL" do
      expect { described_class.entry("source-tool", source: "source-tool") }
        .to raise_error(RuntimeError, /should be a git URL/)
    end

    it "rejects a local path, which does not resolve on another machine" do
      expect { described_class.entry("example-tool", source: "/Users/test/src/example-tool") }
        .to raise_error(RuntimeError, /should be a git URL/)
    end

    it "rejects a file:// git URL, which does not resolve on another machine either" do
      expect { described_class.entry("example-tool", source: "file:///Users/test/src/example-tool") }
        .to raise_error(RuntimeError, /should be a git URL/)
    end

    it "rejects a git query that selects something other than a branch, tag or rev" do
      expect { described_class.entry("source-tool", source: "ssh://git@example.com/tools/example-repo.git?foo=bar") }
        .to raise_error(RuntimeError, /should select a branch, tag or rev/)
    end

    it "rejects an scp-style git remote that cargo cannot parse as a URL" do
      expect { described_class.entry("example-tool", source: "git@example.com:tools/example-tool.git") }
        .to raise_error(RuntimeError, /should be a git URL/)
    end

    it "rejects unknown options" do
      expect { described_class.entry("third-tool", features: ["example-feature"]) }
        .to raise_error(RuntimeError, /unknown options/)
    end
  end

  describe "checking" do
    subject(:checker) { described_class.new }

    before do
      allow(described_class).to receive(:package_outdated?).and_return(false)
    end

    describe "#installed_and_up_to_date?" do
      it "passes the source through when checking a crate installed from a source", :aggregate_failures do
        expect(described_class).to receive(:package_installed?)
          .with("source-tool", source: "ssh://git@example.com/tools/example-repo.git")
          .and_return(true)

        expect(
          checker.installed_and_up_to_date?(
            { name: "source-tool", options: { source: "ssh://git@example.com/tools/example-repo.git" } },
          ),
        ).to be(true)
      end

      it "passes a nil source through for a registry crate", :aggregate_failures do
        expect(described_class).to receive(:package_installed?)
          .with("third-tool", source: nil)
          .and_return(true)

        expect(checker.installed_and_up_to_date?({ name: "third-tool", options: {} })).to be(true)
      end
    end

    describe "#find_actionable" do
      let(:entries) do
        [
          Homebrew::Bundle::Dsl::Entry.new(:cargo, "third-tool"),
          Homebrew::Bundle::Dsl::Entry.new(:cargo, "source-tool",
                                           source: "ssh://git@example.com/tools/example-repo.git"),
          Homebrew::Bundle::Dsl::Entry.new(:brew, "example-formula"),
        ]
      end

      it "returns missing cargo packages" do
        allow(described_class).to receive(:package_installed?) do |name, **|
          name == "third-tool"
        end

        actionable = checker.find_actionable(entries, exit_on_first_error: false, no_upgrade: false, verbose: false)
        expect(actionable).to eq(["Cargo Package source-tool needs to be installed."])
      end
    end
  end

  describe "dumping" do
    subject(:dumper) { described_class }

    context "when cargo is not installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      specify do
        expect(dumper).to have_attributes(packages: be_empty, dump: eql(""))
      end
    end

    context "when cargo is installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(Pathname.new("cargo"))
      end

      it "returns package list", :aggregate_failures do
        expect(described_class).to receive(:command_output)
          .with(Pathname("cargo"), args: ["install", "--list"], print_stderr: true) do
          expect(ENV.fetch("CARGO_HOME", nil)).to eq("~/.cargo")
          expect(ENV.fetch("CARGO_INSTALL_ROOT", nil)).to eq("~/.cargo/bin")
          expect(ENV.fetch("RUSTUP_HOME", nil)).to eq("~/.rustup")
          <<~EOS
            third-tool v13.0.0:
                example-command
            example-tool v0.24.0 (https://example.com/tools/example-tool#3492d620)
          EOS
        end

        expect(dumper.packages).to eql([
          { name: "third-tool", source: nil },
          { name: "example-tool", source: "https://example.com/tools/example-tool" },
        ])
      end

      test_each_hash({
        "a git source with a resolved revision" => {
          origin: "ssh://git@example.com/tool.git#3492d620",
          source: "ssh://git@example.com/tool.git",
          dump:   'cargo "example-tool", source: "ssh://git@example.com/tool.git"',
        },
        "an HTTPS git source"                   => {
          origin: "https://github.com/example/tool#9f0e88bc",
          source: "https://github.com/example/tool",
          dump:   'cargo "example-tool", source: "https://github.com/example/tool"',
        },
        "a tag selector and resolved revision"  => {
          origin: "ssh://git@example.com/tool.git?tag=v4.0.0#3492d620",
          source: "ssh://git@example.com/tool.git?tag=v4.0.0",
          dump:   'cargo "example-tool", source: "ssh://git@example.com/tool.git?tag=v4.0.0"',
        },
        "a local installation path"             => {
          origin: "/Users/test/src/tool",
          source: nil,
          dump:   'cargo "example-tool"',
        },
        "a file:// repository"                  => {
          origin: "file:///Users/test/src/tool#3492d620",
          source: nil,
          dump:   'cargo "example-tool"',
        },
        "an unrecognised origin"                => {
          origin: "registry+sparse",
          source: nil,
          dump:   'cargo "example-tool"',
        },
      }) do |description, fixture|
        it "parses and dumps the package source with #{description}" do
          stub_cargo_list("example-tool v1.0.0 (#{fixture.fetch(:origin)}):\n    example-tool\n")

          expect(packages: dumper.packages, dump: dumper.dump).to eq(
            packages: [{ name: "example-tool", source: fixture.fetch(:source) }],
            dump:     fixture.fetch(:dump),
          )
        end
      end

      it "passes metacharacters in cargo's path literally" do
        cargo = Pathname("cargo; touch /tmp/pwned")
        allow(described_class).to receive(:package_manager_executable).and_return(cargo)
        expect(described_class).to receive(:command_output).with(cargo, args:         ["install", "--list"],
                                                                        print_stderr: true).and_return("")

        dumper.packages
      end

      it "dumps package list" do
        allow(dumper).to receive(:packages).and_return([
          { name: "third-tool", source: nil },
          { name: "example-tool", source: nil },
        ])
        expect(dumper.dump).to eql("cargo \"third-tool\"\ncargo \"example-tool\"")
      end
    end
  end

  describe "installing" do
    before do
      allow(described_class).to receive(:package_outdated?).and_return(false)
    end

    context "when Cargo is not installed" do
      before do
        described_class.reset!
        allow(described_class).to receive(:package_manager_executable).and_return(nil)
      end

      it "tries to install rust", :aggregate_failures do
        expect(Homebrew::Bundle).to \
          receive(:system).with(HOMEBREW_BREW_FILE, "install", "--formula", "rust", verbose: false)
                          .and_return(true)
        expect { described_class.preinstall!("third-tool") }.to raise_error(RuntimeError)
      end
    end
  end

  describe "installing when Cargo is installed" do
    before do
      allow(described_class).to receive_messages(package_outdated?:          false,
                                                 package_manager_executable: Pathname.new("cargo"))
    end

    context "when package is installed" do
      before do
        allow(described_class).to receive(:installed_packages)
          .and_return([{ name: "third-tool", source: nil }])
      end

      it "skips", :aggregate_failures do
        expect(Homebrew::Bundle).not_to receive(:system)
        expect(described_class.preinstall!("third-tool")).to be(false)
      end

      it "does not treat a differently-sourced package as installed" do
        expect(
          described_class.package_installed?("third-tool", source: "https://example.com/tools/third-tool"),
        ).to be(false)
      end
    end

    context "when package is installed from a source" do
      before do
        allow(described_class).to receive(:installed_packages)
          .and_return([{ name: "source-tool", source: "ssh://git@example.com/tools/example-repo.git" }])
      end

      it "treats a matching source as installed" do
        expect(
          described_class.package_installed?("source-tool", source: "ssh://git@example.com/tools/example-repo.git"),
        ).to be(true)
      end

      it "does not treat a different source as installed" do
        expect(
          described_class.package_installed?("source-tool", source: "ssh://git@example.com/tools/example-tool.git"),
        ).to be(false)
      end

      it "does not treat the registry crate of the same name as installed" do
        expect(described_class.package_installed?("source-tool")).to be(false)
      end
    end

    context "when package is not installed" do
      before do
        allow(described_class).to receive_messages(
          package_manager_executable: Pathname.new("/tmp/rust/bin/cargo"), packages: [], installed_packages: [],
        )
      end

      def expect_cargo_install(*options, verbose: false)
        expect(Homebrew::Bundle).to receive(:system)
          .with("/tmp/rust/bin/cargo", "install", "--locked", *options, verbose:) do
            yield if block_given?
            true
          end
      end

      let!(:entries) do
        [
          Homebrew::Bundle::Dsl::Entry.new(:cargo, "third-tool"),
          Homebrew::Bundle::Dsl::Entry.new(:cargo, "example-tool"),
        ]
      end

      it "installs package", :aggregate_failures do
        expect_cargo_install("third-tool") { expect_cargo_environment(check_path: true) }
        expect(described_class.preinstall!("third-tool")).to be(true)
        expect(described_class.install!("third-tool")).to be(true)
      end

      it "installs multiple registry crates in one native batch", :aggregate_failures do
        expect(described_class.batch_installable?("third-tool")).to be(true)
        expect(Homebrew::Bundle).to receive(:system)
          .with("/tmp/rust/bin/cargo", "install", "--locked", "third-tool", "example-tool", verbose: false)
          .and_return(true)

        expect(described_class.install_batch!(entries, verbose: false)).to be(true)
      end

      it "installs a package from a git source by package name", :aggregate_failures do
        source = "ssh://git@example.com/tools/example-repo.git"
        expect_cargo_install("--git", source, "source-tool")
        expect(described_class.preinstall!("source-tool", source:)).to be(true)
        expect(described_class.install!("source-tool", source:)).to be(true)
      end

      it "installs a package from a git branch", :aggregate_failures do
        source = "ssh://git@example.com/tools/example-repo.git"
        expect_cargo_install("--git", source, "--branch", "next", "source-tool", verbose: anything)
        expect(described_class.install!("source-tool", source: "#{source}?branch=next")).to be(true)
      end

      it "installs a package from a pinned git revision", :aggregate_failures do
        source = "ssh://git@example.com/tools/example-repo.git"
        expect_cargo_install("--git", source, "--rev", "3492d620", "source-tool", verbose: anything)
        expect(described_class.install!("source-tool", source: "#{source}?rev=3492d620")).to be(true)
      end

      it "updates dump output after install in the same process" do
        source = "ssh://git@example.com/tools/example-repo.git"
        allow(Homebrew::Bundle).to receive(:system).and_return(true)

        described_class.install!("source-tool", source:)

        expect(described_class.dump).to eql(%Q(cargo "source-tool", source: "#{source}"))
      end
    end
  end

  describe "cleanup" do
    before do
      described_class.reset!
      crates = [
        { name: "third-tool", source: nil },
        { name: "other-tool", source: nil },
        { name: "example-tool", source: nil },
      ]
      allow(described_class).to receive_messages(
        package_manager_executable: Pathname.new("/tmp/rust/bin/cargo"),
        packages:                   crates,
        installed_packages:         crates,
      )
    end

    it "returns packages not in Brewfile entries" do
      entries = [Homebrew::Bundle::Dsl::Entry.new(:cargo, "third-tool")]
      expect(described_class.cleanup_items(entries)).to eql(%w[other-tool example-tool])
    end

    it "returns the uninstall command result" do
      allow(Homebrew::Bundle).to receive(:system).with("/tmp/rust/bin/cargo", "uninstall", "example", verbose: false)
                                                 .and_return(false)

      expect(described_class.uninstall_package!("example", executable: Pathname("/tmp/rust/bin/cargo"))).to be(false)
    end

    it "uninstalls packages with Cargo's environment", :aggregate_failures do
      expect(Homebrew::Bundle).to receive(:system)
        .with("/tmp/rust/bin/cargo", "uninstall", "example", verbose: false) do
          expect_cargo_environment(check_path: true)
          true
        end

      expect { described_class.cleanup!(["example"]) }.to output("Uninstalled 1 cargo package\n").to_stdout
    end

    it "returns frozen empty array when cargo is not installed" do
      allow(described_class).to receive(:package_manager_installed?).and_return(false)
      entries = [Homebrew::Bundle::Dsl::Entry.new(:cargo, "third-tool")]
      expect(described_class.cleanup_items(entries)).to eql([])
    end
  end
end
