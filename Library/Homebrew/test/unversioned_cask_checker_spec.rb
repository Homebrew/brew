# typed: strict
# frozen_string_literal: true

require "plist"
require "unversioned_cask_checker"

RSpec.describe Homebrew::UnversionedCaskChecker do
  sig { returns(Cask::Cask) }
  def app_cask = Cask::Cask.new("app-cask") { app "Test.app" }

  sig { params(bundle: Pathname, short_version: String, version: String, identifier: String).void }
  def write_bundle(bundle, short_version, version, identifier: "sh.brew.test")
    (bundle/"Contents").mkpath
    (bundle/"Contents/Info.plist").write({
      "CFBundleIdentifier"         => identifier,
      "CFBundleShortVersionString" => short_version,
      "CFBundleVersion"            => version,
    }.to_plist)
  end

  sig { params(stdout: String).returns(SystemCommand::Result) }
  def command_result(stdout)
    status = instance_double(Process::Status, success?: true, exitstatus: 0)
    SystemCommand::Result.new([], [[:stdout, stdout]], status, secrets: [])
  end

  # Stands in for downloading and unpacking the cask's primary container.
  sig { params(cask: Cask::Cask, container: T.proc.params(to: Pathname).void).returns(Homebrew::UnversionedCaskChecker) }
  def checker_extracting(cask, &container)
    checker = described_class.new(cask)
    allow(checker.installer).to receive(:extract_primary_container, &container)
    allow(checker.installer).to receive(:process_rename_operations)
    checker
  end

  sig { returns(Homebrew::UnversionedCaskChecker) }
  def pkg_checker
    checker_extracting(Cask::Cask.new("pkg-cask") { pkg "Test.pkg" }) { |to:| FileUtils.touch to/"Test.pkg" }
  end

  # Stands in for `pkgutil --expand-full`, which only exists on macOS.
  sig { params(contents: T.proc.params(extract_dir: Pathname).void).void }
  def stub_expanded_pkg(&contents)
    allow(Sandbox).to receive(:capture).with("pkgutil", any_args) do |_, args:, **|
      extract_dir = args.last
      extract_dir.mkpath
      yield(extract_dir)
    end
  end

  # Stands in for `installer -pkginfo`, which only exists on macOS.
  sig { params(packages: T::Array[String]).void }
  def stub_pkg_packages(packages)
    plist = packages.map { |package| { "Package" => package } }.to_plist
    allow(SystemCommand).to receive(:run).with("installer", any_args).and_return(command_result(plist))
  end

  before do
    # Stands in for the macOS-only `plutil`, as the specs only write XML property lists.
    allow(SystemCommand).to receive(:run).with("plutil", any_args) { |_, args:, **| command_result(args.last.read) }
  end

  describe "#guess_cask_version" do
    it "warns and returns nil for a cask without apps, qlplugins or PKG installers", :aggregate_failures do
      checker = described_class.new(Cask::Cask.new("binary-cask") { binary "tool" })

      expect { expect(checker.guess_cask_version).to be_nil }
        .to output(/Cask binary-cask does not contain any apps, qlplugins or PKG installers\./).to_stderr
    end

    it "returns the version from the app's `Info.plist`" do
      checker = checker_extracting(app_cask) { |to:| write_bundle(to/"Test.app", "1.2.3", "456") }

      expect(checker.guess_cask_version).to eq("1.2.3,456")
    end

    it "reports a container that cannot be extracted and returns nil", :aggregate_failures do
      checker = described_class.new(app_cask)
      allow(checker.installer).to receive(:extract_primary_container)
        .and_raise(ErrorDuringExecution.new(["unzip"], status: 1))

      expect { expect(checker.guess_cask_version).to be_nil }.to output(/`unzip` exited with 1/).to_stderr
    end

    context "with a PKG installer" do
      before { stub_pkg_packages(["sh.brew.test.pkg"]) }

      it "returns the version shared by the bundles inside the PKG" do
        stub_expanded_pkg { |extract_dir| write_bundle(extract_dir/"Payload/Test.app", "2.0", "2.0") }

        expect(pkg_checker.guess_cask_version).to eq("2.0")
      end

      it "falls back to the bundle version in `PackageInfo`" do
        stub_expanded_pkg do |extract_dir|
          (extract_dir/"PackageInfo").write <<~XML
            <pkg-info identifier="sh.brew.test.pkg">
              <bundle id="sh.brew.test" CFBundleShortVersionString="3.0" CFBundleVersion="301"/>
              <bundle-version>
                <bundle id="sh.brew.test"/>
              </bundle-version>
            </pkg-info>
          XML
        end

        expect(pkg_checker.guess_cask_version).to eq("3.0,301")
      end

      it "reports a missing `PackageInfo` and falls back to the `Distribution` product version",
         :aggregate_failures do
        stub_expanded_pkg do |extract_dir|
          (extract_dir/"Distribution").write <<~XML
            <installer-gui-script minSpecVersion="1">
              <product id="sh.brew.test" version="4.5.6"/>
            </installer-gui-script>
          XML
        end

        expect { expect(pkg_checker.guess_cask_version).to eq("4.5.6") }
          .to output(/Test\.pkg does not contain a `PackageInfo` file\./).to_stderr
      end

      it "lists the bundles of a PKG with several packages and no single version", :aggregate_failures do
        stub_pkg_packages(["one", "two"])
        stub_expanded_pkg do |extract_dir|
          write_bundle(extract_dir/"One.app", "1.0", "1.0")
          write_bundle(extract_dir/"Two.app", "2.0", "2.0")
        end

        expect { expect(pkg_checker.guess_cask_version).to be_nil }
          .to output(%r{contains multiple packages: \["one", "two"\]\n.+/One\.app\n.+/Two\.app\n\z}).to_stderr
      end

      it "reports a PKG that cannot be expanded and returns nil", :aggregate_failures do
        allow(Sandbox).to receive(:capture).and_raise(ErrorDuringExecution.new(["pkgutil"], status: 1))

        expect { expect(pkg_checker.guess_cask_version).to be_nil }
          .to output(/Failed to extract Test\.pkg: .*`pkgutil` exited with 1/).to_stderr
      end
    end
  end

  describe "#all_versions" do
    it "finds the app bundle containing a manual installer" do
      cask = Cask::Cask.new("installer-cask") { installer manual: "Test.app/Contents/MacOS/Installer" }
      checker = checker_extracting(cask) { |to:| write_bundle(to/"Test.app", "1.2.3", "456") }

      expect(checker.all_versions.transform_values(&:to_h))
        .to eq({ "sh.brew.test" => { short_version: "1.2.3", version: "456" } })
    end

    it "returns the versions of the bundles inside a PKG" do
      stub_expanded_pkg do |extract_dir|
        write_bundle(extract_dir/"Payload/Test.app", "2.0", "200", identifier: "sh.brew.pkg-app")
      end

      expect(pkg_checker.all_versions.transform_values(&:to_h))
        .to eq({ "sh.brew.pkg-app" => { short_version: "2.0", version: "200" } })
    end

    it "raises when a PKG cannot be expanded" do
      allow(Sandbox).to receive(:capture).and_raise(ErrorDuringExecution.new(["pkgutil"], status: 1))

      expect { pkg_checker.all_versions }.to raise_error(ErrorDuringExecution, /`pkgutil` exited with 1/)
    end
  end
end
