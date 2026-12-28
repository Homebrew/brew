# typed: true
# frozen_string_literal: true

require "utils/pypi"
require "formulary"

RSpec.describe PyPI do
  subject(:pypi_package_url) do
    "https://files.pythonhosted.org/packages/b0/3f/2e1dad67eb172b6443b5eb37eb885a054a55cfd733393071499514140282/" \
      "snakemake-5.29.0.tar.gz"
  end

  let(:old_pypi_package_url) do
    "https://files.pythonhosted.org/packages/6f/c4/da52bfdd6168ea46a0fe2b7c983b6c34c377a8733ec177cc00b197a96a9f/" \
      "snakemake-5.28.0.tar.gz"
  end

  def non_pypi_package_url = "https://github.com/pypa/pip-audit/releases/download/v2.5.6/v2.5.6.tar.gz"

  def package_checksum = "47417307d08ecb0707b3b29effc933bd63d8c8e3ab15509c62b685b7614c6568"
  def old_package_checksum = "2367ce91baf7f8fa7738d33aff9670ffdf5410bbac49aeb209f73b45a3425046"

  def stub_pypi_release(version, url, checksum, path: "snakemake/#{version}/json")
    allow(Utils::Curl).to receive(:curl_output)
      .with("https://pypi.org/pypi/#{path}", "--location", "--fail")
      .and_return(
        instance_double(SystemCommand::Result,
                        status: instance_double(Process::Status, success?: true),
                        stdout: JSON.generate(info: { name: "snakemake", version: },
                                              urls: [{ packagetype: "sdist", url:, digests: { sha256: checksum } }])),
      )
  end

  describe ".input_packages" do
    it "deduplicates the main and extra packages with normalised names" do
      main = PyPI::Package.new("Example_Name==1.0")
      extras = [PyPI::Package.new("example-name==1.0"), PyPI::Package.new("other==2.0")]

      expect(described_class.input_packages(main, extras, ignore_non_pypi_packages: false).map(&:to_s))
        .to eq(["example-name==1.0", "other==2.0"])
    end

    it "allows extra packages without a main package" do
      extra = PyPI::Package.new("example==1.0")

      expect(described_class.input_packages(nil, [extra], ignore_non_pypi_packages: false)).to eq([extra])
    end

    it "rejects conflicting versions of the same package" do
      main = PyPI::Package.new("example==1.0")
      extra = PyPI::Package.new("example==2.0")

      expect { described_class.input_packages(main, [extra], ignore_non_pypi_packages: false) }
        .to raise_error(SystemExit).and output(/Conflicting versions.*example.*1.0, 2.0/).to_stderr
    end

    it "checks conflicts between extra packages too" do
      extras = [PyPI::Package.new("example==1.0"), PyPI::Package.new("example==2.0")]

      expect { described_class.input_packages(nil, extras, ignore_non_pypi_packages: false) }
        .to raise_error(SystemExit).and output(/Conflicting versions.*example/).to_stderr
    end

    it "rejects non-PyPI extra packages by default" do
      extra = PyPI::Package.new(non_pypi_package_url, is_url: true)

      expect { described_class.input_packages(nil, [extra], ignore_non_pypi_packages: false) }
        .to raise_error(SystemExit).and output(/is not available on PyPI/).to_stderr
    end

    it "preserves non-PyPI extra packages when requested" do
      extra = PyPI::Package.new(non_pypi_package_url, is_url: true)

      expect(described_class.input_packages(nil, [extra], ignore_non_pypi_packages: true)).to eq([extra])
    end
  end

  describe ".main_package" do
    let(:package_formula) do
      formula do
        T.bind(self, T.class_of(Formula))
        url "https://files.pythonhosted.org/packages/example-1.0.tar.gz"
        version "1.0"
      end
    end

    it "retains the current version when resolving an explicit package name" do
      expect(described_class.main_package(package_formula, package_name: "example")&.to_s)
        .to eq("example==1.0")
    end

    it "does not pin the current version when a new version was requested" do
      expect(described_class.main_package(package_formula, package_name: "example",
                                                           version:      "2.0")&.to_s).to eq("example")
    end

    it "allows the main package to be omitted" do
      expect(described_class.main_package(package_formula, package_name: "")).to be_nil
    end

    it "fails for a formula without a stable URL" do
      head_only_formula = formula do
        T.bind(self, T.class_of(Formula))
        head "https://github.com/example/foo.git", branch: "main"
      end

      expect { described_class.main_package(head_only_formula) }
        .to raise_error(SystemExit)
        .and output(/formula_name has no stable URL to determine the main Python package from/).to_stderr
    end
  end

  describe PyPI::Package do
    let(:package) { described_class.new("snakemake") }
    let(:other_package) { described_class.new("virtualenv==20.2.0") }

    def package_with_version = described_class.new("snakemake==5.28.0")
    def package_with_extra = described_class.new("snakemake[foo]")
    def package_with_extra_and_version = described_class.new("snakemake[foo]==5.28.0")
    def package_from_pypi_url = described_class.new(pypi_package_url, is_url: true)
    def package_from_non_pypi_url = described_class.new(non_pypi_package_url, is_url: true)

    describe "initialize" do
      test_each([
        ["foo", { name: "foo" }],
        ["foo[bar]", { name: "foo", extras: ["bar"] }],
        ["foo[bar,baz]", { extras: ["bar", "baz"] }],
        ["foo==1.2.3", { name: "foo", version: "1.2.3" }],
        ["foo[bar]==1.2.3", { extras: ["bar"], version: "1.2.3" }],
        ["foo[bar,baz]==1.2.3", { extras: ["bar", "baz"], version: "1.2.3" }],
      ]) do |requirement, attributes|
        it "parses #{requirement}" do
          expect(described_class.new(requirement)).to have_attributes(attributes)
        end
      end

      it "parses the name and version from a PyPI URL" do
        expect(described_class.new(pypi_package_url, is_url: true))
          .to have_attributes(name: "snakemake", version: "5.29.0")
      end
    end

    describe ".version=" do
      it "sets for package names" do
        package = described_class.new("snakemake==5.28.0")
        expect { package.version = "5.29.0" }.to change(package, :version).from("5.28.0").to("5.29.0")
      end

      it "sets for PyPI package URLs" do
        package = described_class.new(old_pypi_package_url, is_url: true)
        expect { package.version = "5.29.0" }.to change(package, :version).from("5.28.0").to("5.29.0")
      end

      it "fails for non-PYPI package URLs" do
        package = described_class.new(non_pypi_package_url, is_url: true)

        expect { package.version = "1.2.3" }.to raise_error(ArgumentError)
      end
    end

    describe ".valid_pypi_package?" do
      it "accepts package names and PyPI URLs" do
        expect([package, package_from_pypi_url]).to all(have_attributes(valid_pypi_package?: true))
      end

      it "rejects non-PyPI URLs" do
        expect(package_from_non_pypi_url.valid_pypi_package?).to be false
      end
    end

    describe ".pypi_info" do
      it "resolves the same name with and without extras" do
        stub_pypi_release("5.29.0", pypi_package_url, package_checksum, path: "snakemake/json")
        expect([package.pypi_info.first, package_with_extra.pypi_info.first]).to all(eq("snakemake"))
      end

      it "gets release information for a pinned version" do
        stub_pypi_release("5.28.0", old_pypi_package_url, old_package_checksum)
        expect(package_with_version.pypi_info).to eq ["snakemake", old_pypi_package_url, old_package_checksum,
                                                      "5.28.0"]
      end

      it "gets release information from a PyPI URL" do
        stub_pypi_release("5.29.0", pypi_package_url, package_checksum)
        expect(package_from_pypi_url.pypi_info).to eq ["snakemake", pypi_package_url, package_checksum, "5.29.0"]
      end

      it "gets pypi info from a package name and specified version" do
        stub_pypi_release("5.29.0", pypi_package_url, package_checksum)
        expect(package.pypi_info(new_version: "5.29.0")).to eq ["snakemake", pypi_package_url, package_checksum,
                                                                "5.29.0"]
      end

      it "gets pypi info from a package name with overridden version" do
        stub_pypi_release("5.29.0", pypi_package_url, package_checksum)
        expect(package_with_version.pypi_info(new_version: "5.29.0"))
          .to eq ["snakemake", pypi_package_url, package_checksum, "5.29.0"]
      end

      it "gets pypi info from a package name, extras and version" do
        stub_pypi_release("5.28.0", old_pypi_package_url, old_package_checksum)
        expect(package_with_extra_and_version.pypi_info)
          .to eq ["snakemake", old_pypi_package_url, old_package_checksum, "5.28.0"]
      end

      it "gets pypi info from a url with overridden version" do
        stub_pypi_release("5.28.0", old_pypi_package_url, old_package_checksum)
        expect(package_from_pypi_url.pypi_info(new_version: "5.28.0"))
          .to eq ["snakemake", old_pypi_package_url, old_package_checksum, "5.28.0"]
      end

      def stub_pypi_response(stdout)
        status = instance_double(Process::Status, success?: true)
        result = instance_double(SystemCommand::Result, status:, stdout:)
        allow(Utils::Curl).to receive(:curl_output).and_return(result)
      end

      def stub_pypi_distributions(*urls)
        stub_pypi_response(JSON.generate(info: { name: "snakemake", version: "5.29.0" }, urls:))
      end

      def platform_wheel
        { packagetype: "bdist_wheel", filename: "snakemake-5.29.0-cp313-cp313-macosx_11_0_arm64.whl" }
      end

      it "returns nil when PyPI does not answer with JSON" do
        stub_pypi_response("<html></html>")

        expect(package.pypi_info).to be_nil
      end

      it "uses a pure Python wheel when there is no source distribution" do
        url = "https://files.pythonhosted.org/packages/snakemake-5.29.0-py3-none-any.whl"
        pure_wheel = { packagetype: "bdist_wheel", filename: File.basename(url), url:,
                       digests: { sha256: package_checksum } }
        stub_pypi_distributions(platform_wheel, pure_wheel)

        expect(package.pypi_info).to eq ["snakemake", url, package_checksum, "5.29.0"]
      end

      it "reports a package that only has platform-specific wheels", :aggregate_failures do
        stub_pypi_distributions(platform_wheel)
        info = T.let(["unset"], T.nilable(T::Array[String]))

        expect { info = package.pypi_info }
          .to output(/snakemake exists on PyPI but lacks a suitable source distribution/).to_stderr
        expect(info).to be_nil
      end

      it "describes the missing distribution instead when ignoring errors" do
        stub_pypi_distributions(platform_wheel)

        expect(package.pypi_info(ignore_errors: true))
          .to eq ["", "", "", "", "no suitable source distribution on PyPI"]
      end
    end

    describe "==" do
      it "compares packages by name and never equals anything else", :aggregate_failures do
        expect(package).to eq(package_with_version)
        expect(package).not_to eq("snakemake")
      end
    end

    describe ".to_s" do
      test_each(%w[snakemake snakemake==5.28.0 snakemake[foo] snakemake[foo]==5.28.0]) do |requirement|
        it "preserves #{requirement}" do
          expect(described_class.new(requirement).to_s).to eq(requirement)
        end
      end

      it "includes the version from a PyPI URL" do
        expect(package_from_pypi_url.to_s).to eq "snakemake==5.29.0"
      end
    end

    describe ".same_package?" do
      it "returns false for different packages" do
        expect(package.same_package?(other_package)).to be false
      end

      it "returns true for the same package" do
        expect(package.same_package?(package_with_version)).to be true
      end

      it "returns true for the same package with different versions" do
        expect(package_with_version.same_package?(described_class.new("snakemake==5.29.0"))).to be true
      end

      it "returns true for the same package with different capitalization" do
        expect(package.same_package?(described_class.new("SNAKEMAKE"))).to be true
      end
    end

    describe "<=>" do
      it "returns -1" do
        expect(package <=> other_package).to eq(-1)
      end

      it "returns 0" do
        expect(package <=> package_with_version).to eq 0
      end

      it "returns 1" do
        expect(other_package <=> package_with_extra_and_version).to eq 1
      end
    end
  end

  describe ".release_info" do
    it "gets the source distribution for a version" do
      stub_pypi_release("5.29.0", pypi_package_url, package_checksum)
      expect(described_class.release_info("snakemake", "5.29.0"))
        .to eq ["snakemake", pypi_package_url, package_checksum, "5.29.0"]
    end
  end

  describe ".pip_report" do
    it "refuses metadata inspection when the sandbox is unavailable" do
      allow(Sandbox).to receive(:available?).and_return(false)
      expect { described_class.pip_output(["/bin/echo", "metadata"]) }.to raise_error(RuntimeError, /sandbox/)
    end

    it "refuses metadata inspection inside another sandbox" do
      allow(Sandbox).to receive_messages(available?: true, avoid_nested_sandboxing?: true)
      expect { described_class.pip_output(["/bin/echo", "metadata"]) }
        .to raise_error(RuntimeError, /another sandbox/)
    end

    it "filters packages uploaded within the last day", :aggregate_failures do
      system "true"

      allow(Utils).to receive(:popen_read).and_raise("unsandboxed metadata")
      expect(described_class).to receive(:pip_output).with([
        Utils::Path.formula_opt_libexec("python")/"bin/python", "-m", "pip", "install", "-q",
        "--disable-pip-version-check", "--dry-run", "--ignore-installed",
        "--uploaded-prior-to=P1D", "--report=/dev/stdout", "snakemake"
      ], print_stderr: false).and_return('{"install":[]}')

      expect(described_class.pip_report([PyPI::Package.new("snakemake")])).to eq([])
    end

    it "shows pip's errors and the release cooldown when pip finds no matching release" do
      error = ErrorDuringExecution.new(["pip"], status: 1, output: [[:stderr, <<~EOS.chomp]])
        ERROR: Could not find a version that satisfies the requirement snakemake==5.29.0 (from versions: 5.28.0)
        \e[31mERROR:\e[0m No matching distribution found for snakemake==5.29.0
      EOS
      allow(described_class).to receive(:pip_output).and_raise(error)

      expect { described_class.pip_report([PyPI::Package.new("snakemake==5.29.0")]) }
        .to raise_error(SystemExit)
        .and output(/^ERROR: No matching .*5\.29\.0\nPyPI releases .* 1 day are skipped\./).to_stderr
    end

    it "does not repeat pip's errors when they were already printed" do
      error = ErrorDuringExecution.new(["pip"], status: 1, output: [[:stderr, "No matching distribution found\n"]])
      allow(described_class).to receive(:pip_output).and_raise(error)

      expect { described_class.pip_report([PyPI::Package.new("snakemake==5.29.0")], print_stderr: true) }
        .to raise_error(SystemExit).and output(/`\.\nPyPI releases/).to_stderr
    end

    context "when pip reports a different checksum for the existing archive" do
      let(:resource) { Resource.new("snakemake") }

      before do
        resource.url(pypi_package_url)
        resource.sha256(package_checksum)
        report = { install: [{
          metadata: { name: "snakemake", version: "5.29.0" }, is_direct: false, is_yanked: false,
          download_info: { url: pypi_package_url, archive_info: { hashes: { sha256: "f" * 64 } } }
        }] }
        allow(described_class).to receive(:pip_output).and_return(JSON.generate(report))
        stub_pypi_release("5.29.0", pypi_package_url, old_package_checksum)
      end

      it "queries PyPI" do
        package = described_class.pip_report([PyPI::Package.new("snakemake")]).fetch(0)

        expect(package.pypi_info(existing_resource: resource))
          .to eq(["snakemake", pypi_package_url, old_package_checksum, "5.29.0"])
      end
    end

    context "with a package exempt from cooldown" do
      let(:main) { PyPI::Package.new("snakemake==5.29.0") }

      let(:dependency) { PyPI::Package.new("pyyaml==6.0") }

      before do
        system "true"

        main
        dependency
      end

      it "passes its direct URL to pip", :aggregate_failures do
        sdist_url = "https://files.pythonhosted.org/packages/snakemake-5.29.0.tar.gz"
        allow(main).to receive(:pypi_info).and_return(["snakemake", sdist_url, "a" * 64, "5.29.0"])

        allow(Utils).to receive(:popen_read).and_raise("unsandboxed metadata")
        expect(described_class).to receive(:pip_output).with([
          Utils::Path.formula_opt_libexec("python")/"bin/python", "-m", "pip", "install", "-q",
          "--disable-pip-version-check", "--dry-run", "--ignore-installed",
          "--uploaded-prior-to=P1D", "--report=/dev/stdout",
          sdist_url, "pyyaml==6.0"
        ], print_stderr: false).and_return('{"install":[]}')

        expect(described_class.pip_report([main, dependency], ignore_cooldown_package: main)).to eq([])
      end
    end

    context "with extras on a package exempt from cooldown" do
      let(:main) { PyPI::Package.new("snakemake[foo]==5.29.0") }

      before do
        system "true"

        main
      end

      it "preserves the extras on the direct URL", :aggregate_failures do
        sdist_url = "https://files.pythonhosted.org/packages/snakemake-5.29.0.tar.gz"
        allow(main).to receive(:pypi_info).and_return(["snakemake", sdist_url, "a" * 64, "5.29.0"])

        allow(Utils).to receive(:popen_read).and_raise("unsandboxed metadata")
        expect(described_class).to receive(:pip_output).with([
          Utils::Path.formula_opt_libexec("python")/"bin/python", "-m", "pip", "install", "-q",
          "--disable-pip-version-check", "--dry-run", "--ignore-installed",
          "--uploaded-prior-to=P1D", "--report=/dev/stdout",
          "snakemake[foo] @ #{sdist_url}"
        ], print_stderr: false).and_return('{"install":[]}')

        expect(described_class.pip_report([main], ignore_cooldown_package: main)).to eq([])
      end
    end

    context "when its sdist URL is unavailable" do
      before { system "true" }

      it "keeps the ignored-cooldown package cooled", :aggregate_failures do
        main = PyPI::Package.new("snakemake==5.29.0")
        allow(main).to receive(:pypi_info).and_return(nil)

        allow(Utils).to receive(:popen_read).and_raise("unsandboxed metadata")
        expect(described_class).to receive(:pip_output).with([
          Utils::Path.formula_opt_libexec("python")/"bin/python", "-m", "pip", "install", "-q",
          "--disable-pip-version-check", "--dry-run", "--ignore-installed",
          "--uploaded-prior-to=P1D", "--report=/dev/stdout",
          "snakemake==5.29.0"
        ], print_stderr: false).and_return('{"install":[]}')

        expect(described_class.pip_report([main], ignore_cooldown_package: main)).to eq([])
      end
    end
  end

  describe ".pip_report when running sandboxed metadata commands" do
    before do
      if !Sandbox.available? || Sandbox.nested_sandbox?
        allow(Sandbox).to receive_messages(available?: true, avoid_nested_sandboxing?: false)
        sandbox = Sandbox.new
        allow(Sandbox).to receive(:new).and_return(sandbox)
        allow(sandbox).to receive(:sandbox_command) { |args, _tmpdir| args }
        allow(sandbox).to receive(:apply_before_exec?).and_return(false)
      end
    end

    let(:source) do
      source = mktmpdir
      source.cd do
        system "git", "init", "--quiet"
        (source/"pyproject.toml").write("[project]\nname = 'tool'\n")
        system "git", "add", "pyproject.toml"
        system "git", "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Initial commit"
        system "git", "tag", "v0.20.1"
        (source/"pyproject.toml").write("[project]\nname = 'newer-tool'\n")
        system "git", "-c", "commit.gpgsign=false", "commit", "--quiet", "-am", "Newer commit"
      end
      source
    end

    it "captures metadata with a minimal sandbox environment" do
      ENV["HOMEBREW_METADATA_TEST"] = "parent value"
      expect(described_class.pip_output(["/bin/sh", "-c", 'printf %s "${HOMEBREW_METADATA_TEST:-clean}"']))
        .to eq("clean")
    end

    it "passes proxy settings into the sandbox" do
      ENV["HTTPS_PROXY"] = "http://proxy.example:3128"
      expect(described_class.pip_output(["/bin/sh", "-c", 'printf %s "${HTTPS_PROXY:-clean}"']))
        .to eq("http://proxy.example:3128")
    end

    it "warns when the available sandbox cannot isolate metadata changes" do
      allow(Sandbox).to receive(:full_write_isolation?).and_return(false)
      expect { described_class.pip_output(["/bin/echo", "metadata"]) }
        .to output(/cannot restrict file permissions or ownership/).to_stderr
    end

    it "runs metadata inspection without a terminal" do
      expect(described_class.pip_output(["/bin/sh", "-c",
                                         "if [ -t 0 ]; then printf terminal; else printf pipe; fi"]))
        .to eq("pipe")
    end

    test_each(%w[http_proxy HTTPS_PROXY all_proxy]) do |proxy|
      it "redacts proxy credentials from #{proxy} diagnostics" do
        allow(Context).to receive(:current).and_return(Context::ContextStruct.new(debug: true, verbose: true))
        ENV[proxy] = "http://user:#{proxy}p$a=ss@proxy.example:3128"
        expect { described_class.pip_output(["/usr/bin/false"]) }
          .to raise_error(ErrorDuringExecution, /#{proxy}=\*{6} /)
          .and output(/#{proxy}=\*{6} /).to_stderr
      end
    end

    it "redacts authenticated proxies from printed output" do
      allow(Sandbox).to receive(:full_write_isolation?).and_return(true)
      ENV["HTTPS_PROXY"] = "http://user:p$a=ss@proxy.example:3128"
      ENV["http_proxy"] = ""

      expect { described_class.pip_output(["/bin/sh", "-c", 'printf %s "$HTTPS_PROXY" >&2'], print_stderr: true) }
        .to output("******").to_stderr
    end

    it "preserves authenticated and empty proxy settings in the command environment" do
      ENV["HTTPS_PROXY"] = "http://user:p$a=ss@proxy.example:3128"
      ENV["http_proxy"] = ""

      expect(described_class.pip_output(["/bin/sh", "-c", 'printf "%s|%s" "$HTTPS_PROXY" "${http_proxy-unset}"']))
        .to eq("http://user:p$a=ss@proxy.example:3128|")
    end

    context "with authenticated proxies" do
      before { ENV["HTTPS_PROXY"] = "http://user:p$a=ss@proxy.example:3128" }

      it "redacts credentials from failure output and serialised errors", :aggregate_failures do
        expect { described_class.pip_output(["/bin/sh", "-c", 'printf %s "$HTTPS_PROXY"; exit 1']) }
          .to raise_error(ErrorDuringExecution) { |error|
                expect([error.message, error.output.to_s, Utils.child_error_hash(error).to_s].join)
                  .not_to include(ENV.fetch("HTTPS_PROXY"))
              }
      end
    end

    context "with the configured Git executable" do
      before do
        git = mktmpdir/"custom-git"
        git.write <<~SH
          #!/bin/sh
          printf 'git version 2.50.1'
        SH
        git.chmod 0755
        ENV["HOMEBREW_GIT"] = git.to_s
      end

      it "runs the Git shim" do
        expect(described_class.pip_output([HOMEBREW_SHIMS_PATH/"shared/git", "--version"]))
          .to eq("git version 2.50.1")
      end
    end

    context "with SSH resources" do
      before do
        ssh = mktmpdir/"ssh"
        ssh.write <<~SH
          #!/bin/sh
          exec git-upload-pack #{source.to_s.shellescape}
        SH
        ssh.chmod 0755
        ENV["GIT_SSH_COMMAND"] = ssh.to_s.shellescape
        ENV["GIT_SSH_VARIANT"] = "ssh"
      end

      it "fetches with their download settings before inspecting local metadata" do
        resource = Resource.new("tool")
        resource.url "ssh://user@gitlab.example/tool", using: :git, tag: "v0.20.1",
                     revision: Utils.popen_read("git", "-C", source, "rev-parse", "v0.20.1").chomp

        expect(described_class.pip_output(["/bin/sh", "-c", 'cat "$1/pyproject.toml"', "brew-pypi", resource]))
          .to eq("[project]\nname = 'tool'\n")
      end
    end
  end

  describe ".update_python_resources!" do
    subject(:non_pypi_formula) do
      path.write <<~RUBY
        class Foo < Formula
          url "#{url}"
          sha256 "#{"a" * 64}"

          def install
            bin.install "foo"
          end
        end
      RUBY
      Formulary.from_contents("foo", path, path.read)
    end

    let(:path) { mktmpdir/"foo.rb" }

    before do
      allow(Formula).to receive(:[]).with("python").and_return(instance_double(Formula, ensure_installed!: true))
    end

    context "for dependency and package metadata resolution" do
      let(:test_formula) { Formulary.from_contents("foo", path, path.read) }

      before do
        path.write <<~RUBY
          class Foo < Formula
            url "ssh://git@gitlab.example/foo.git", tag: "v1.0"
            depends_on "python@3.14"

            def install
              bin.install "foo"
            end
          end
        RUBY
        test_formula
        python = instance_double(Formula, name: "python@3.14", version: Version.new("3.14"),
                                          any_version_installed?: true, ensure_installed!: true)
        allow(test_formula.deps.fetch(0)).to receive(:to_formula).and_return(python)
        allow(Formula).to receive(:[]).with("python@3.14").and_return(python)
        allow(described_class).to receive(:pip_output)
          .with(array_including(Utils::Path.formula_opt_libexec("python@3.14")/"bin/python",
                                test_formula.resource), any_args)
          .and_return('{"install":[{"metadata":{"name":"foo","version":"1.0"},"is_direct":true,"requested":true}]}')
      end

      it "uses the stable resource and selected Python" do
        expect(described_class.update_python_resources!(test_formula, quiet: true)).to be true
      end
    end

    context "without querying the release API" do
      let(:contents) do
        <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"

            resource "snakemake" do
              url "#{pypi_package_url}"
              sha256 "#{package_checksum}"
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
      end

      before do
        path.write(contents)
        report = { install: [{ metadata: { name: "foo", version: "1.0" } }, {
          metadata: { name: "snakemake", version: "5.29.0" }, is_direct: false, is_yanked: false,
          download_info: { url: pypi_package_url, archive_info: { hashes: { sha256: package_checksum } } }
        }] }
        allow(described_class).to receive(:pip_output).and_return(JSON.generate(report))
      end

      it "keeps an existing PyPI source archive confirmed by pip",
         :aggregate_failures do
        expect(Utils::Curl).not_to receive(:curl_output)

        described_class.update_python_resources!(Formulary.from_contents("foo", path, contents),
                                                 package_name: "foo", quiet: true)
        expect(path.read).to eq(contents)
      end
    end

    context "with non-PyPI stable URL and pypi_packages defined" do
      def url = "https://github.com/example/foo/archive/refs/tags/v1.0.tar.gz"

      let(:test_formula) { Formulary.from_contents("foo", path, path.read) }

      let(:bar_sha) { "b" * 64 }

      def bar_url = "https://files.pythonhosted.org/packages/bar-1.0.tar.gz"

      before do
        path.write <<~RUBY
          class Foo < Formula
            url "#{url}"
            sha256 "#{"a" * 64}"

            pypi_packages

            def install
              bin.install "foo"
            end
          end
        RUBY
        test_formula

        bar_sha
        bar_package = PyPI::Package.new("bar==1.0")

        allow(bar_package).to receive(:pypi_info).and_return(["bar", bar_url, bar_sha, "1.0", nil])
        allow(described_class).to receive(:pip_report)
          .and_return([PyPI::Package.new("foo==1.0", direct: true), bar_package])
      end

      it "works on a formula", :aggregate_failures do
        expect(described_class.update_python_resources!(test_formula, version: "1.0")).to be true
        expect(path.read).to eq <<~RUBY
          class Foo < Formula
            url "#{url}"
            sha256 "#{"a" * 64}"

            pypi_packages

            resource "bar" do
              url "#{bar_url}"
              sha256 "#{bar_sha}"
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
      end
    end

    context "with unavailable optional Python dependencies" do
      let(:test_formula) do
        formula("vim-custom") do
          T.bind(self, T.class_of(Formula))
          url "https://github.com/vim/vim/archive/refs/tags/v9.2.1350.tar.gz"
          depends_on "python@3.14" => :optional
        end
      end

      it "skips non-PyPI formulae", :no_api do
        expect(described_class.update_python_resources!(test_formula, version:                  "9.2.1350",
                                                                      ignore_non_pypi_packages: true))
          .to be false
      end
    end

    def url = "https://github.com/example/foo/archive/refs/tags/v1.0.tar.gz"

    shared_context "with a non-PyPI stable URL and no pypi_packages defined" do
      def report = '{"install":[{"metadata":{"name":"foo","version":"1.0"},"is_direct":true,"requested":true}]}'

      before do
        allow(described_class).to receive(:pip_output).and_return(report)
      end
    end

    context "with a non-PyPI stable URL and no pypi_packages defined" do
      include_context "with a non-PyPI stable URL and no pypi_packages defined"

      it "raises an error by default when provided a version" do
        expect { described_class.update_python_resources!(non_pypi_formula, version: "1.0", quiet: true) }
          .to output(/main package is not a PyPI package/).to_stderr
          .and raise_error(SystemExit)
      end

      it "returns false if ignore_non_pypi_packages is set when provided a version" do
        expect(described_class.update_python_resources!(non_pypi_formula,
                                                        version:                  "1.0",
                                                        quiet:                    true,
                                                        ignore_non_pypi_packages: true)).to be false
      end
    end

    context "with a non-PyPI stable URL and no pypi_packages defined when PyPI lacks the formula version" do
      include_context "with a non-PyPI stable URL and no pypi_packages defined"

      before do
        allow(Utils::Curl).to receive(:curl_output)
          .and_return(instance_double(SystemCommand::Result,
                                      status: instance_double(Process::Status, success?: false)))
      end

      it "resolves the named package's extras against the stable URL" do
        expect(described_class).to receive(:pip_output)
          .with(array_including("--report=/dev/stdout", "foo[bar] @ #{url}"), any_args)
          .and_return(report)

        described_class.update_python_resources!(non_pypi_formula, package_name: "foo[bar]", quiet: true)
      end
    end

    context "with a non-PyPI stable URL and no pypi_packages defined when it has the formula version" do
      include_context "with a non-PyPI stable URL and no pypi_packages defined"

      before do
        pypi_json = {
          info: { name: "foo", version: "1.0" },
          urls: [{ packagetype: "sdist", url: "https://files.pythonhosted.org/packages/foo-1.0.tar.gz",
                   digests: { sha256: "b" * 64 } }],
        }.to_json
        allow(Utils::Curl).to receive(:curl_output)
          .and_return(instance_double(SystemCommand::Result,
                                      status: instance_double(Process::Status, success?: true), stdout: pypi_json))
      end

      it "resolves the named package from PyPI" do
        expect(described_class).to receive(:pip_output)
          .with(array_including("--report=/dev/stdout", "foo[bar]==1.0"), any_args)
          .and_return(report)

        described_class.update_python_resources!(non_pypi_formula, package_name: "foo[bar]", quiet: true)
      end
    end

    context "with livecheck blocks" do
      let(:livecheck_resource) do
        <<~RUBY
          resource "aws-lambda-rie" do
            url "https://github.com/aws/aws-lambda-runtime-interface-emulator/archive/refs/tags/v1.0.tar.gz"
            sha256 "#{"c" * 64}"

            livecheck do
              url "https://github.com/aws/aws-lambda-runtime-interface-emulator/releases"
              regex(/^v?(\\d+(?:\\.\\d+)+)$/i)
            end
          end
        RUBY
      end

      let(:contents) do
        <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-0.9.tar.gz"
              sha256 "#{"b" * 64}"
            end

          #{livecheck_resource}

            def install
              bin.install "foo"
            end
          end
        RUBY
      end

      let(:livecheck_package) { PyPI::Package.new("aws-lambda-rie==1.0") }

      before do
        path.write(contents)
        package = PyPI::Package.new("bar==1.0")

        allow(described_class).to receive(:pip_report)
          .and_return([PyPI::Package.new("foo==1.0"), package, livecheck_package])
        allow(package).to receive(:pypi_info)
          .and_return(["bar", "https://files.pythonhosted.org/packages/bar-1.0.tar.gz", "d" * 64, "1.0", nil])
      end

      it "keeps resources", :aggregate_failures do
        expect(livecheck_package).not_to receive(:pypi_info)

        described_class.update_python_resources!(Formulary.from_contents("foo", path, contents),
                                                 package_name: "foo", quiet: true)

        expect(path.read).to eq <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-1.0.tar.gz"
              sha256 "#{"d" * 64}"
            end

          #{livecheck_resource}

            def install
              bin.install "foo"
            end
          end
        RUBY
      end
    end

    context "with test resources with livecheck blocks" do
      let(:test_resource) do
        <<~RUBY
          resource "homebrew-test-resource", :test do
            url "https://example.com/v1.0.tar.gz"
            sha256 "#{"c" * 64}"
          end
        RUBY
      end

      before do
        contents = <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-0.9.tar.gz"
              sha256 "#{"b" * 64}"
            end

            #{test_resource}
            def install
              bin.install "foo"
            end
          end
        RUBY
        path.write(contents)
        package = PyPI::Package.new("bar==1.0")

        allow(described_class).to receive(:pip_report).and_return([PyPI::Package.new("foo==1.0"), package])
        allow(package).to receive(:pypi_info)
          .and_return(["bar", "https://files.pythonhosted.org/packages/bar-1.0.tar.gz", "d" * 64, "1.0", nil])

        described_class.update_python_resources!(Formulary.from_contents("foo", path, contents),
                                                 package_name: "foo", quiet: true)
      end

      it "keeps those resources" do
        expect(path.read).to eq <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-1.0.tar.gz"
              sha256 "#{"d" * 64}"
            end

            #{test_resource}
            def install
              bin.install "foo"
            end
          end
        RUBY
      end
    end

    context "with patched resources" do
      let(:contents) do
        <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-0.9.tar.gz"
              sha256 "#{"b" * 64}"

              # Avoid a vulnerable dependency
              patch do
                file "Patches/foo/bar.patch"
              end

              # Fix the build
              patch do
                url "https://github.com/example/bar/commit/#{"e" * 40}.patch?full_index=1"
                sha256 "#{"f" * 64}"
              end

              patch :DATA
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
      end

      let(:formula) { Formulary.from_contents("foo", path, contents) }
      let(:package) { PyPI::Package.new("bar==1.0") }

      before do
        path.write(contents)
        allow(described_class).to receive(:pip_report).and_return([PyPI::Package.new("foo==1.0"), package])
        allow(package).to receive(:pypi_info)
          .and_return(["bar", "https://files.pythonhosted.org/packages/bar-1.0.tar.gz", "d" * 64, "1.0", nil])
      end

      it "keeps patches when the version changes", :aggregate_failures do
        described_class.update_python_resources!(formula, package_name: "foo", quiet: true)

        expect(path.read).to eq(contents.sub("bar-0.9", "bar-1.0").sub("b" * 64, "d" * 64))
        expect(Utils::AST::FormulaAST.valid_bump?(contents, path.read)).to be(true)
      end

      it "warns about patches for resources that are no longer required" do
        allow(described_class).to receive(:pip_report).and_return([PyPI::Package.new("foo==1.0")])

        expect { described_class.update_python_resources!(formula, package_name: "foo", quiet: true) }
          .to output(/Patches not kept for resources: bar$/).to_stderr
      end
    end

    context "with a non-PyPI main package" do
      let(:test_formula) do
        path.write("class Foo < Formula\n  url \"#{non_pypi_package_url}\"\nend\n")
        Formulary.from_contents("foo", path, path.read)
      end

      let(:main_package) { PyPI::Package.new("foo==1.0", direct: true) }

      it "rejects conflicting versions of the main package" do
        allow(described_class).to receive(:pip_report).and_return([main_package])

        expect { described_class.update_python_resources!(test_formula, extra_packages: ["foo[bar]"], quiet: true) }
          .to raise_error(SystemExit).and output(/Conflicting versions.*foo.*1.0, $/).to_stderr
      end

      it "rejects conflicting versions of the main package when pip fails" do
        report = { install: [{ metadata: { name: "foo", version: "1.0" }, is_direct: true, requested: true }] }
        allow(described_class).to receive(:pip_output).and_raise(ErrorDuringExecution.new(["pip"], status: 1))
        allow(described_class).to receive(:pip_output).with(array_including("--no-deps"))
                                                      .and_return(JSON.generate(report))

        expect { described_class.update_python_resources!(test_formula, extra_packages: ["foo==2.0"], quiet: true) }
          .to raise_error(SystemExit).and output(/Conflicting versions.*foo.*1.0, 2.0/).to_stderr
      end

      it "keeps dependencies from direct URLs" do
        report = { install: [
          { metadata: { name: "foo", version: "1.0" }, is_direct: true, requested: true },
          { metadata: { name: "snakemake", version: "5.28.0" }, is_direct: true, requested: false },
        ] }
        allow(described_class).to receive(:pip_output).and_return(JSON.generate(report))
        stub_pypi_release("5.28.0", old_pypi_package_url, old_package_checksum)

        expect { described_class.update_python_resources!(test_formula, quiet: true, print_only: true) }
          .to output(/\A  resource "snakemake" do$/).to_stdout
      end
    end

    context "when requested" do
      let(:exempted) do
        contents = <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-0.9.tar.gz"
              sha256 "#{"b" * 64}"
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
        path.write(contents)
        bar = PyPI::Package.new("bar==1.0")

        allow(bar).to receive(:pypi_info)
          .and_return(["bar", "https://files.pythonhosted.org/packages/bar-1.0.tar.gz", "d" * 64, "1.0", nil])
        exempted = T.let(nil, T.nilable(PyPI::Package))
        allow(described_class).to receive(:pip_report) do |_packages, **kwargs|
          exempted = kwargs[:ignore_cooldown_package] if kwargs.key?(:ignore_cooldown_package)
          [PyPI::Package.new("foo==1.0"), bar]
        end

        described_class.update_python_resources!(Formulary.from_contents("foo", path, contents),
                                                 package_name: "foo", quiet: true,
                                                 ignore_main_package_cooldown: true)
        exempted
      end

      it "exempts the main package from the cooldown" do
        expect(exempted&.name).to eq "foo"
      end
    end

    context "with a PyPI stable URL" do
      let(:contents) do
        <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            def install
              bin.install "foo"
            end
          end
        RUBY
      end
      let(:pypi_formula) { Formulary.from_contents("foo", path, contents) }
      let(:bar) { PyPI::Package.new("bar==1.0") }

      def bar_url = "https://files.pythonhosted.org/packages/bar-1.0.tar.gz"

      def update_resources(package_name: "foo", **options)
        described_class.update_python_resources!(pypi_formula, package_name:, quiet: true, **options)
      end

      before do
        path.write(contents)
        allow(described_class).to receive(:pip_report).and_return([PyPI::Package.new("foo==1.0"), bar])
        allow(bar).to receive(:pypi_info).and_return(["bar", bar_url, "d" * 64, "1.0", nil])
      end

      it "prints the resource blocks without changing the formula when asked to", :aggregate_failures do
        resource_block = <<~RUBY.gsub(/^/, "  ")
          resource "bar" do
            url "#{bar_url}"
            sha256 "#{"d" * 64}"
          end
        RUBY

        expect { update_resources(print_only: true) }.to output(resource_block).to_stdout
        expect(path.read).to eq(contents)
      end

      it "fails when PyPI has no information about a package" do
        allow(bar).to receive(:pypi_info).and_return(nil)

        expect { update_resources }
          .to raise_error(SystemExit)
          .and output(/Unable to resolve some dependencies\. Please update the resources for "foo" manually\./)
          .to_stderr
      end

      it "fails when PyPI has no URL or checksum for a package" do
        allow(bar).to receive(:pypi_info).and_return(["bar", "", "", "1.0", nil])

        expect { update_resources }
          .to raise_error(SystemExit)
          .and output(%r{Unable to find the URL and/or sha256 for the "bar" resource\.}).to_stderr
      end

      it "leaves a note about a package that PyPI has no information about when ignoring errors" do
        allow(bar).to receive(:pypi_info).and_return(nil)

        expect { update_resources(print_only: true, ignore_errors: true) }
          .to output("  # RESOURCE-ERROR: Unable to resolve \"bar==1.0\" (unknown failure)\n").to_stdout
      end

      it "leaves a note about a package that PyPI has no URL or checksum for when ignoring errors" do
        allow(bar).to receive(:pypi_info).and_return(["bar", "", "", "1.0", nil])

        expect { update_resources(print_only: true, ignore_errors: true) }
          .to output("  # RESOURCE-ERROR: Unable to resolve \"bar==1.0\" (unable to find URL and/or sha256)\n")
          .to_stdout
      end

      it "fails when the main package is skipped without extra packages" do
        expect { update_resources(package_name: "") }
          .to raise_error(SystemExit)
          .and output(/The main package was skipped but no PyPI `extra_packages` were provided\./).to_stderr
      end

      it "resolves the requested version of the main package" do
        expect(described_class).to receive(:pip_report)
          .with([have_attributes(to_s: "foo==2.0")], any_args)
          .and_return([PyPI::Package.new("foo==2.0"), bar])

        update_resources(version: "2.0")
      end

      it "fails when a formula needed to update the resources does not exist" do
        allow(Formula).to receive(:[]).with("rust").and_raise(FormulaUnavailableError.new("rust"))

        expect { update_resources(dependencies: ["rust"]) }
          .to raise_error(SystemExit)
          .and output(/Formula "rust" not found but it is a dependency to update "foo" resources\./).to_stderr
      end

      it "fails when a formula needed to update the resources is not installed" do
        rust = instance_double(Formula, any_version_installed?: false)
        allow(Formula).to receive(:[]).with("rust").and_return(rust)

        expect { update_resources(dependencies: ["rust"]) }
          .to raise_error(SystemExit)
          .and output(/Missing formulae required to update "foo" resources: rust/).to_stderr
      end

      it "installs missing formulae needed to update the resources when asked to", :aggregate_failures do
        rust = instance_double(Formula, any_version_installed?: false)
        allow(Formula).to receive(:[]).with("rust").and_return(rust)
        expect(rust).to receive(:ensure_installed!)

        expect { update_resources(dependencies: ["rust"], install_dependencies: true) }
          .to output(/Installing formulae required to update "foo" resources: rust/).to_stdout
      end
    end

    context "with a dependency on Python older than 3.12" do
      let(:contents) do
        <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            depends_on "python@3.11"

            def install
              bin.install "foo"
            end
          end
        RUBY
      end
      let(:pypi_formula) { Formulary.from_contents("foo", path, contents) }

      before do
        path.write(contents)
        python = instance_double(Formula, name: "python@3.11", version: Version.new("3.11"),
                                          any_version_installed?: true, ensure_installed!: true)
        allow(pypi_formula.deps.fetch(0)).to receive(:to_formula).and_return(python)
        allow(Formula).to receive(:[]).with("python@3.11").and_return(python)
        bar = PyPI::Package.new("bar==1.0")
        allow(bar).to receive(:pypi_info)
          .and_return(["bar", "https://files.pythonhosted.org/packages/bar-1.0.tar.gz", "d" * 64, "1.0", nil])
        setuptools = PyPI::Package.new("setuptools==70.0")
        allow(described_class).to receive(:pip_report)
          .and_return([PyPI::Package.new("foo==1.0"), bar, setuptools], [setuptools])
      end

      it "leaves setuptools out of the resources" do
        described_class.update_python_resources!(pypi_formula, package_name: "foo", quiet: true)

        expect(path.read.scan(/resource "(.+)" do/).flatten).to eq(["bar"])
      end
    end

    context "with resources separated by another stanza" do
      let(:contents) do
        <<~RUBY
          class Foo < Formula
            url "https://files.pythonhosted.org/packages/foo-1.0.tar.gz"
            sha256 "#{"a" * 64}"

            resource "bar" do
              url "https://files.pythonhosted.org/packages/bar-0.9.tar.gz"
              sha256 "#{"b" * 64}"
            end

            license "MIT"

            resource "baz" do
              url "https://files.pythonhosted.org/packages/baz-0.9.tar.gz"
              sha256 "#{"c" * 64}"
            end

            def install
              bin.install "foo"
            end
          end
        RUBY
      end

      before do
        path.write(contents)
        allow(described_class).to receive(:pip_report).and_return([PyPI::Package.new("foo==1.0")])
      end

      it "fails without changing the formula", :aggregate_failures do
        pypi_formula = Formulary.from_contents("foo", path, contents)

        expect { described_class.update_python_resources!(pypi_formula, package_name: "foo", quiet: true) }
          .to raise_error(SystemExit)
          .and output(/Unable to update resource blocks for "foo" automatically\. Please update them manually\./)
          .to_stderr
        expect(path.read).to eq(contents)
      end
    end
  end

  describe "resolver failures" do
    let(:resource) do
      Resource.new("foo") do
        url "ssh://git@gitlab.example/foo.git", tag: "v1.0"
      end
    end
    let(:package) { PyPI::Package.new(resource.url, is_url: true, resource:) }

    before do
      allow(Formula).to receive(:[]).with("python").and_return(instance_double(Formula, ensure_installed!: true))
      allow(described_class).to receive(:pip_output).and_raise(ErrorDuringExecution.new(["pip"], status: 1))
    end

    it "renders resource URLs in failed metadata commands" do
      expect { described_class.pip_report([package, PyPI::Package.new("bar")]) }
        .to raise_error(ArgumentError, %r{--report /dev/stdout ssh://git@gitlab\.example/foo\.git`})
    end

    it "renders resource URLs in failed dependency commands" do
      expect { described_class.pip_report([package]) }
        .to output(%r{--report=/dev/stdout ssh://git@gitlab\.example/foo\.git`}).to_stderr
        .and raise_error(SystemExit)
    end
  end

  describe "update_pypi_url" do
    it "updates url to new version" do
      stub_pypi_release("5.29.0", pypi_package_url, package_checksum)
      expect(described_class.update_pypi_url(old_pypi_package_url, "5.29.0")).to eq pypi_package_url
    end

    it "returns nil for invalid versions" do
      allow(Utils::Curl).to receive(:curl_output)
        .with("https://pypi.org/pypi/snakemake/0.0.0/json", "--location", "--fail")
        .and_return(instance_double(SystemCommand::Result, status: instance_double(Process::Status, success?: false)))
      expect(described_class.update_pypi_url(old_pypi_package_url, "0.0.0")).to be_nil
    end

    it "returns nil for non-pypi urls" do
      expect(described_class.update_pypi_url(non_pypi_package_url, "1.1")).to be_nil
    end

    it "returns nil for PyPI URLs without a package version" do
      url = "https://files.pythonhosted.org/packages/snakemake.tar.gz"

      expect(described_class.update_pypi_url(url, "5.29.0")).to be_nil
    end
  end
end
