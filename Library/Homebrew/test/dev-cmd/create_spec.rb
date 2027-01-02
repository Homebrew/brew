# typed: true
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/create"

RSpec.describe Homebrew::DevCmd::Create do
  let(:url) { "file://#{TEST_FIXTURE_DIR}/tarballs/testball-0.1.tbz" }
  let(:formula_file) { CoreTap.instance.new_formula_path("testball") }

  it_behaves_like "parseable arguments"

  it "refuses to create a Ruby formula alongside an existing JSONC recipe", :no_api do
    write_test_file(formula_file.sub_ext(".jsonc"), "{}")
    allow(Utils::Editor).to receive(:open)
    create = described_class.new(["--cmake", "--set-name=testball", url])
    expect { create.run }.to raise_error(RuntimeError, /testball\.jsonc already exists/)
  end

  it "refuses to create a Ruby cask alongside an existing JSONC recipe", :no_api do
    write_test_file(CoreCaskTap.instance.new_cask_path("testball").sub_ext(".jsonc"), "{}")
    allow(Utils::Editor).to receive(:open)
    create = described_class.new(["--cask", "--set-name=Testball", url])
    expect { create.run }.to raise_error(Cask::CaskAlreadyCreatedError)
  end

  context "with a third-party tap", :no_api do
    after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"alice" }

    test_each_hash({ "--cmake" => "homebrew/core", "--cask" => "homebrew/cask" }) do |option, official_tap|
      it "rejects JSONC outside #{official_tap} before fetching" do
        tap = Tap.fetch("alice/tools")
        (tap.path/"Formula").mkpath
        allow(Utils::Editor).to receive(:open)
        allow_any_instance_of(Resource).to receive(:fetch).and_raise("unexpected download")
        create = described_class.new(["--jsonc", option, "--tap=#{tap.name}", "--set-name=testball", url])
        expect { create.run }.to raise_error(UsageError, /#{official_tap}/)
      end
    end
  end

  it "round-trips a mixed-case formula name using the JSONC filename", :no_api do
    allow(Utils::Editor).to receive(:open)
    described_class.new(["--jsonc", "--cmake", "--set-name=Testball", url]).run
    expect(Formulary.from_path(formula_file.sub_ext(".jsonc")).name).to eq("testball")
  end

  it "creates an offline CMake JSONC formula with a test", :aggregate_failures do
    allow(Utils::Editor).to receive(:open)
    create = described_class.new(["--jsonc", "--cmake", "--set-name=testball", "--set-license=MIT", url])
    expect { create.run }.to output(/Please audit/).to_stdout
    path = formula_file.sub_ext(".jsonc")
    expect(JSON.parse(path.read)).to include("version" => "0.1", "sha256" => TESTBALL_SHA256, "license" => "MIT",
                                             "install" => ["cmake", "cmake --build", "cmake --install"])
    expect(Formulary.from_path(path).test_defined?).to be(true)
    expect(formula_file).not_to exist
  end

  test_each_hash({ "--autotools" => [], "--meson" => %w[meson ninja] }) do |option, tools|
    it "declares the build tools for #{option} in JSONC" do
      allow(Utils::Editor).to receive(:open)
      described_class.new(["--jsonc", option, "--set-name=testball", url]).run
      formula = Formulary.from_path(formula_file.sub_ext(".jsonc"))
      expect(formula.deps.select(&:build?).map(&:name)).to eq(tools)
    end
  end

  it "creates a JSONC cask with a literal URL and app artifact", :aggregate_failures do
    CoreCaskTap.instance.path.mkpath
    allow(Utils::Editor).to receive(:open)
    create = described_class.new(["--jsonc", "--cask", "--set-name=Testball", url])
    expect { create.run }.to output(/Please run/).to_stdout
    path = CoreCaskTap.instance.new_cask_path("testball").sub_ext(".jsonc")
    expect(JSON.parse(path.read)).to include("url" => url, "sha256" => TESTBALL_SHA256,
                                             "artifacts" => [{ "app" => ["Testball.app"] }])
    expect(Cask::CaskLoader.from_path(path).token).to eq("testball")
  end

  it "refuses unsupported JSONC templates before writing a file" do
    create = described_class.new(["--jsonc", "--python", "--no-fetch", "--set-name=testball", url])
    expect { create.run }.to raise_error(UsageError, /JSON/)
  end

  it "explains invalid formula names and prompts until given a usable name" do
    create = described_class.new(["--no-fetch", "https://github.com/myon98/98fmplayer/archive/refs/tags/v0.1.14.tar.gz"])
    allow($stdin).to receive(:gets).and_return("foo..bar\n", "fmplayer98\n", nil)
    allow(Utils::Editor).to receive(:open)
    allow(create).to receive(:puts)

    expect { create.run }.to output("Formula name: Formula name: ").to_stdout.and(
      output(/98fmplayer.*Ruby class names must start with an uppercase letter.*Foo\.Bar/m).to_stderr,
    )
  end

  it "asks for --set-name when input ends without a valid formula name" do
    create = described_class.new(["--no-fetch", "https://brew.sh/foo..bar-1.0.tgz"])
    allow($stdin).to receive(:gets).and_return(nil)
    allow(create).to receive(:print)

    expect { create.run }.to raise_error(SystemExit).and output(/Foo\.Bar.*--set-name/m).to_stderr
  end

  context "when asking to confirm the formula name detected from the URL" do
    subject(:create) { described_class.new(["--no-fetch", url]) }

    before { allow(Utils::Editor).to receive(:open) }

    it "uses the entered name" do
      allow($stdin).to receive(:gets).and_return("otherball\n")

      expect { create.run }
        .to output(/\AFormula name \[testball\]: Please audit and test formula.*brew test otherball\n\z/m).to_stdout
    end

    it "keeps the detected name when none is entered" do
      allow($stdin).to receive(:gets).and_return("\n")

      expect { create.run }
        .to output(/\AFormula name \[testball\]: Please audit and test formula.*brew test testball\n\z/m).to_stdout
    end
  end

  it "refuses to create a formula with a disallowed name" do
    expect { described_class.new(["--no-fetch", "--set-name=pip", url]).run }
      .to raise_error(SystemExit).and output(<<~EOS).to_stderr
        Error: The formula 'pip' is not allowed to be created.
        pip is part of the python formula:
          brew install python

        To create it anyway, pass `--force`.
      EOS
  end

  it "refuses to create a formula whose name is already an alias" do
    write_test_file(formula_file, <<~RUBY)
      class Testball < Formula
        url "https://brew.sh/testball-0.1.tbz"
      end
    RUBY
    CoreTap.instance.alias_dir.mkpath
    FileUtils.ln_s formula_file, CoreTap.instance.alias_dir/"testball-alias"
    # `Formula.aliases` is memoised for the whole process, so it may predate this alias.
    allow(Formula).to receive(:aliases).and_return(["testball-alias"])

    expect { described_class.new(["--no-fetch", "--set-name=testball-alias", url]).run }
      .to raise_error(SystemExit)
      .and output(/The formula 'testball' is already aliased to 'testball-alias'\./).to_stderr
  end

  it "adds Python resources to a formula created with `--python`", :aggregate_failures do
    require "utils/pypi"
    allow(Utils::Editor).to receive(:open)
    allow(Utils::GemSetup).to receive(:install_bundler_gems!).with(groups: ["ast"])
    expect(PyPI).to receive(:update_python_resources!)
      .with(an_object_having_attributes(name: "testball"), ignore_non_pypi_packages: true)

    expect { described_class.new(["--no-fetch", "--python", "--set-name=testball", url]).run }
      .to output(/Please audit and test formula before submitting/).to_stdout
  end

  it "creates formula and cask files with the download's checksum", :aggregate_failures, :integration_test do
    checksum = %Q(sha256 "#{TESTBALL_SHA256}")
    brew "create", "--set-name=Testball", url, "HOMEBREW_EDITOR" => "/bin/cat"

    expect(formula_file).to exist
    expect(formula_file.each_line.map(&:strip)).to include(checksum)

    CoreCaskTap.instance.path.mkpath
    expect(brew("create", "--cask", "--set-name=Testball", url, "HOMEBREW_EDITOR" => "/bin/cat")).to be_a_success

    expect(CoreCaskTap.instance.new_cask_path("testball").each_line.map(&:strip)).to include(checksum)
  end

  it "generates valid cask tokens" do
    t = Cask::Utils.token_from("A FooBar_Baz++!")
    expect(t).to eq("a-foobar-baz-plus-plus")
  end

  it "retains @ in cask tokens" do
    t = Cask::Utils.token_from("test@preview")
    expect(t).to eq("test@preview")
  end

  it "does not prefill a livecheck block when the app is not installed" do
    expect(described_class.new([url]).find_appcast_for(Pathname("/Applications/Nonexistent Homebrew Test.app")))
      .to be_nil
  end

  it "announces the appcast found in an app", :aggregate_failures do
    app = (mktmpdir/"Test.app").tap(&:mkpath)
    appcast = Cask::Appcast::Result.new(url: "https://brew.sh/appcast.xml", strategy: :sparkle)
    allow(Cask::Appcast).to receive(:find).with(app).and_return(appcast)

    expect { expect(described_class.new([url]).find_appcast_for(app)).to eq(appcast) }
      .to output("==> Found :sparkle appcast: https://brew.sh/appcast.xml\n").to_stdout
  end

  describe "#generate_zap_for" do
    subject(:generated_zap) { described_class.new([url]).generate_zap_for(app) }

    let(:app) { (mktmpdir/"Test.app").tap(&:mkpath) }
    let(:generate_zap_output) do
      "==> Scanning for files matching \"Test\"...\nzap trash: \"~/Library/Preferences/com.example.test.plist\"\n"
    end

    before do
      # Like the real `Utils.popen_read`, return the output as binary.
      allow(Utils).to receive(:popen_read)
        .with(args: [HOMEBREW_BREW_FILE, "generate-zap", "--name", app.basename(".app").to_s], err: :err)
        .and_return(generate_zap_output.b)
    end

    it { is_expected.to eq('zap trash: "~/Library/Preferences/com.example.test.plist"') }

    it "shows errors from `brew generate-zap`, e.g. a missing Full Disk Access permission" do
      expect(Utils).to receive(:popen_read)
        .with(args: [HOMEBREW_BREW_FILE, "generate-zap", "--name", "Test"], err: :err)
        .and_return(generate_zap_output.b)

      generated_zap
    end

    context "when the app is not installed" do
      let(:app) { Pathname("/Applications/Nonexistent Homebrew Test.app") }

      it { is_expected.to be_nil }
    end

    context "when `brew generate-zap` finds nothing" do
      let(:generate_zap_output) { "==> Scanning for files matching \"Test\"...\nzap :not_required\n" }

      it { is_expected.to be_nil }
    end

    context "when the app name is not ASCII" do
      let(:app) { (mktmpdir/"Übersicht.app").tap(&:mkpath) }
      let(:generate_zap_output) do
        "==> Scanning for files matching \"Übersicht\"...\nzap trash: \"~/Library/Application Support/Übersicht\"\n"
      end

      it { is_expected.to eq('zap trash: "~/Library/Application Support/Übersicht"') }
    end
  end

  describe "#find_app_in" do
    subject(:app) { create.find_app_in(download)&.first }

    let(:create) { described_class.new([url]) }
    let(:download) { TEST_FIXTURE_DIR/"cask/caffeine.zip" }

    before { allow(create).to receive(:find_appcast_for) }

    it { is_expected.to eq(Pathname("Caffeine.app")) }

    it "reads the appcast of the app in the download" do
      expect(create).to receive(:find_appcast_for)
        .with(satisfy { |path| path.basename.to_s == "Caffeine.app" && path.directory? })
      app
    end

    context "when the app is in a subdirectory" do
      let(:download) { TEST_FIXTURE_DIR/"cask/MyFancyApp.zip" }

      it { is_expected.to eq(Pathname("MyFancyApp/MyFancyApp.app")) }
    end

    context "when the download has no app" do
      let(:download) { TEST_FIXTURE_DIR/"cask/MyFancyPkg.zip" }

      it { is_expected.to be_nil }
    end

    context "when the download has several apps" do
      let(:download) { TEST_FIXTURE_DIR/"cask/caffeine-suite.zip" }

      it { is_expected.to be_nil }
    end

    context "when the download can't be unpacked" do
      before { allow(UnpackStrategy).to receive(:detect).and_raise(RuntimeError, "No mounts found") }

      it { expect { app }.to output(/Unable to unpack the download/).to_stderr }
    end
  end

  describe "#run with `--cask`" do
    subject(:cask_file) do
      create.run
      CoreCaskTap.instance.new_cask_path("test").read
    end

    let(:create) { described_class.new(["--cask", "--set-name=Test", "--no-fetch", url]) }
    let(:generated_zap) { nil }

    before do
      CoreCaskTap.instance.path.mkpath
      allow(Utils::Editor).to receive(:open)
      allow(create).to receive(:puts)
      allow(create).to receive_messages(find_appcast_for: nil, generate_zap_for: generated_zap)
    end

    it "says what to run when no `zap` stanza is generated" do
      expect(cask_file).to end_with <<~RUBY
          # Install and launch the app, then run `brew generate-zap test`.
          # Documentation: https://docs.brew.sh/Cask-Cookbook#zap-creation
          zap trash: ""
        end
      RUBY
    end

    context "when a `zap` stanza is generated" do
      let(:generated_zap) { "zap trash: [\n  \"~/Library/Caches/com.example.test\",\n]" }

      it "indents it inside the cask" do
        expect(cask_file).to end_with <<~RUBY
            # Check that each path belongs to the app.
            # Documentation: https://docs.brew.sh/Cask-Cookbook#zap-creation
            zap trash: [
              "~/Library/Caches/com.example.test",
            ]
          end
        RUBY
      end
    end

    context "when the URL has no version" do
      let(:create) do
        described_class.new(["--cask", "--set-name=Test", "--no-fetch", "https://brew.sh/downloads/test.zip"])
      end

      it "leaves the version and checksum empty and the URL as given" do
        expect(cask_file)
          .to include(%Q(  version ""\n  sha256 ""\n\n  url "https://brew.sh/downloads/test.zip"\n))
      end
    end

    context "without `--set-name`" do
      let(:create) { described_class.new(["--cask", "--no-fetch", url]) }

      it "asks for the cask name, defaulting to the download's name", :aggregate_failures do
        allow($stdin).to receive(:gets).and_return("\n")

        expect { create.run }.to output("Cask name [testball-0.1]: ").to_stdout
        expect(CoreCaskTap.instance.new_cask_path("testball-01").read).to include('  name "testball-0.1"')
      end

      it "names the cask as entered", :aggregate_failures do
        allow($stdin).to receive(:gets).and_return("Other Ball\n")

        expect { create.run }.to output("Cask name [testball-0.1]: ").to_stdout
        expect(CoreCaskTap.instance.new_cask_path("other-ball").read).to include('  name "Other Ball"')
      end
    end

    context "when the download contains an app" do
      let(:create) do
        described_class.new(["--cask", "--set-name=Test", "--set-version=1.0",
                             "file://#{TEST_FIXTURE_DIR}/cask/caffeine.zip"])
      end

      it { is_expected.to include('  app "Caffeine.app"') }

      it "scans an installed copy of that app" do
        expect(create).to receive(:generate_zap_for).with(Pathname("/Applications/Caffeine.app"))
        cask_file
      end
    end
  end
end
