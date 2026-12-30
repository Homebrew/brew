# typed: strict
# frozen_string_literal: true

require "cask/caskroom"
require "cask/info"

RSpec.describe Cask::Caskroom do
  before { described_class.expected_caskroom_group = nil }
  after { described_class.expected_caskroom_group = nil }

  describe ".ensure_caskroom_exists" do
    test_each([
      [true, "staff", false, 0],
      [true, "staff", true, 0],
      [true, "admin", true, 0020],
      [true, "brew-users", false, 0020],
      [true, "12345", false, 0],
      [false, "staff", false, 0020],
    ]) do |(macos, group, admin, group_write)|
      it "sets group write permissions for #{[macos, group, admin]}" do
        path = mktmpdir/"Caskroom"
        allow(described_class).to receive_messages(path:, expected_caskroom_group: group,
                                                   shared_caskroom_group: macos ? "staff" : nil,
                                                   caskroom_group_correct?: true)
        allow(Etc).to receive(:getgrnam).with("admin").and_return(instance_double(Etc::Group, gid: 80))
        allow(Process).to receive(:groups).and_return(admin ? [80] : [])

        described_class.ensure_caskroom_exists

        expect(path.stat.mode & 0022).to eq(group_write)
      end
    end

    it "changes the group when sudo is unnecessary and the group is wrong" do
      Dir.mktmpdir do |dir|
        path = Pathname(dir)/"Caskroom"
        allow(described_class).to receive(:path).and_return(path)
        allow(described_class).to receive(:caskroom_group_correct?).with(path).and_return(false)
        allow(SystemCommand).to receive(:run).and_call_original
        expect(SystemCommand).to receive(:run)
          .with("chgrp", args: [described_class.expected_caskroom_group, path], sudo: nil)

        described_class.ensure_caskroom_exists
      end
    end

    it "skips changing the group when it is already correct" do
      Dir.mktmpdir do |dir|
        path = Pathname(dir)/"Caskroom"
        allow(described_class).to receive(:path).and_return(path)
        allow(described_class).to receive(:caskroom_group_correct?).with(path).and_return(true)
        expect(described_class).not_to receive(:chgrp_path)

        described_class.ensure_caskroom_exists
      end
    end

    it "changes the group with sudo when the parent is not writable and the group is wrong" do
      Dir.mktmpdir do |dir|
        path = Pathname(dir)/"sub"/"Caskroom"
        parent = path.parent
        allow(described_class).to receive_messages(path:, caskroom_group_correct?: false)
        allow(path).to receive(:parent).and_return(parent)
        allow(parent).to receive(:writable?).and_return(false)
        allow(SystemCommand).to receive(:run)

        expect(described_class).to receive(:chgrp_path).with(path, nil)

        described_class.ensure_caskroom_exists
      end
    end

    it "skips changing the group when it is already correct and the parent is not writable" do
      Dir.mktmpdir do |dir|
        path = Pathname(dir)/"sub"/"Caskroom"
        parent = path.parent
        allow(described_class).to receive_messages(path:, caskroom_group_correct?: true)
        allow(path).to receive(:parent).and_return(parent)
        allow(parent).to receive(:writable?).and_return(false)
        allow(SystemCommand).to receive(:run)

        expect(described_class).not_to receive(:chgrp_path)

        described_class.ensure_caskroom_exists
      end
    end

    it "explains the sudo prompt when the parent is not writable in a terminal" do
      path = mktmpdir.tap { |dir| dir.chmod(0555) }/"Caskroom"
      allow(described_class).to receive_messages(path:, caskroom_group_correct?: true)
      allow(SystemCommand).to receive_messages(run: nil, sudo_available?: true)
      allow($stdout).to receive(:tty?).and_return(true)
      ENV.delete("SUDO_ASKPASS")

      expect(described_class).to receive(:ohai)
        .with("Creating Caskroom directory: #{path}", "Using `sudo` to create it and set its ownership.")

      described_class.ensure_caskroom_exists
    end

    it "skips sudo on Linux when the parent is user-writable", :aggregate_failures, :needs_linux do
      Dir.mktmpdir do |dir|
        path = Pathname(dir)/"Caskroom"
        allow(described_class).to receive(:path).and_return(path)
        expect(SystemCommand).not_to receive(:run).with(anything, hash_including(sudo: true))
        allow(SystemCommand).to receive(:run).and_call_original

        described_class.ensure_caskroom_exists

        expect(path).to be_directory
        expect(path.stat.gid).to eq(Process.egid)
      end
    end
  end

  describe ".caskroom_group_correct?" do
    it "uses the effective group for a non-admin account" do
      ENV.delete("HOMEBREW_NO_SUDO")
      allow(Process).to receive(:groups).and_return([Process.egid])
      allow(Etc).to receive(:getgrnam).with("admin").and_return(instance_double(Etc::Group, gid: Process.egid + 1))
      allow(Etc).to receive(:getgrgid).with(Process.egid).and_return(instance_double(Etc::Group, name: "brewer"))

      expect(described_class.expected_caskroom_group).to eq("brewer")
    end

    it "uses the effective group when sudo is disabled" do
      ENV["HOMEBREW_NO_SUDO"] = "1"
      allow(Etc).to receive(:getgrgid).with(Process.egid).and_return(instance_double(Etc::Group, name: "brewer"))

      expect(described_class.expected_caskroom_group).to eq("brewer")
    end

    context "when the group lookup is unsuccessful", :every_os do
      test_each([false, true]) do |raises|
        it "uses a safe fallback (raises: #{raises})" do
          ENV["HOMEBREW_NO_SUDO"] = "1"
          allow(Etc).to receive(:getgrgid).with(Process.egid) { raise ArgumentError if raises }

          expect(described_class.expected_caskroom_group).to eq(OS.linux? ? "root" : Process.egid.to_s)
        end
      end
    end

    test_each([12345, 54321]) do |gid|
      it "checks numeric group ownership for GID #{gid}" do
        path = Pathname("/tmp/Caskroom")
        allow(path).to receive(:stat).and_return(instance_double(File::Stat, gid:))
        allow(described_class).to receive(:expected_caskroom_group).and_return("12345")

        expect(described_class.caskroom_group_correct?(path)).to eq(gid == 12345)
      end
    end

    it "checks the admin group on macOS", :needs_macos do
      ENV.delete("HOMEBREW_NO_SUDO")
      allow(Process).to receive(:groups).and_return([1])
      path = Pathname("/tmp/Caskroom")
      allow(path).to receive(:stat).and_return(instance_double(File::Stat, gid: 1))
      allow(Etc).to receive(:getgrnam).with("admin").and_return(instance_double(Etc::Group, gid: 1))

      expect(described_class.caskroom_group_correct?(path)).to be true
    end

    it "checks the current user's primary group on Linux", :needs_linux do
      group_name = "primary-group"
      path = Pathname("/tmp/Caskroom")
      allow(path).to receive(:stat).and_return(instance_double(File::Stat, gid: 1))
      allow(Etc).to receive(:getgrgid).with(Process.egid).and_return(instance_double(Etc::Group, name: group_name))
      allow(Etc).to receive(:getgrnam).with(group_name).and_return(instance_double(Etc::Group, gid: 1))

      expect(described_class.caskroom_group_correct?(path)).to be true
    end

    it "returns false when the expected group is unavailable" do
      allow(described_class).to receive(:expected_caskroom_group).and_return("missing")
      allow(Etc).to receive(:getgrnam).with("missing").and_return(nil)

      expect(described_class.caskroom_group_correct?(Pathname("/tmp/Caskroom"))).to be false
    end
  end

  describe ".cask_installed? with a temporary caskroom" do
    sig { returns(Pathname) }
    let(:dir) { mktmpdir }

    before { allow(described_class).to receive(:path).and_return(dir) }

    it "reports a missing cask" do
      expect(described_class.cask_installed?("foo")).to be(false)
    end

    context "with an installed cask" do
      before do
        casks_dir = dir/"foo/.metadata/1.0/20250101000000.000/Casks"
        casks_dir.mkpath
        (casks_dir/"foo.rb").write("cask \"foo\"\n")
      end

      it "checks cask metadata without loading a Cask object", :aggregate_failures do
        expect(described_class.cask_installed?("foo")).to be(true)
        expect(described_class.cask_installed?("homebrew/cask/foo")).to be(true)
        expect(described_class.cask_installed_version("foo")).to eq("1.0")
      end
    end
  end

  describe ".cask_installed_caskfile" do
    sig { returns(String) }
    let(:dir) { mktmpdir.to_s }

    before { allow(described_class).to receive(:path).and_return(Pathname(dir)) }

    it "checks old-token metadata" do
      casks_dir = Pathname(dir)/"old-foo/.metadata/1.0/20250101000000.000/Casks"
      casks_dir.mkpath
      caskfile = casks_dir/"old-foo.rb"
      caskfile.write("cask \"old-foo\"\n")

      expect(described_class.cask_installed_caskfile("foo", old_tokens: ["old-foo"])).to eq(caskfile)
    end
  end

  describe ".casks", :trust_store do
    sig { params(dir: Pathname, token: String, tap: T.nilable(Tap), version: String).void }
    def setup_cask_metadata(dir, token, tap: nil, version: "1.0")
      casks_dir = dir/token/".metadata"/version/"20250101000000.000"/"Casks"
      casks_dir.mkpath
      (casks_dir/"#{token}.rb").write <<~RUBY
        cask "#{token}" do
          version "#{version}"
        end
      RUBY

      receipt = dir/token/".metadata"/AbstractTab::FILENAME
      receipt.write JSON.generate({
        source: {
          tap:     tap&.name,
          version: version,
        },
      })
    end

    sig { returns(Tap) }
    subject(:test_tap) { Tap.fetch("thirdparty", "foo") }

    sig { returns(String) }
    let(:token) { "untrusted-cask" }

    it "does not load the cask loader when no casks are installed" do
      Dir.mktmpdir do |dir|
        allow(described_class).to receive(:path).and_return(Pathname(dir))
        expect(described_class).not_to receive(:require)

        described_class.casks
      end
    end

    context "with a subset of installed tokens" do
      before do
        dir = mktmpdir.to_s
        allow(described_class).to receive(:path).and_return(Pathname(dir))
        setup_cask_metadata(Pathname(dir), "selected-cask")
        setup_cask_metadata(Pathname(dir), "unrelated-cask")
      end

      it "loads only the requested tokens", :aggregate_failures do
        expect(Cask::CaskLoader).to receive(:load_prefer_installed).with("selected-cask", config: nil, warn: false)
                                                                   .and_call_original

        expect(described_class.casks(tokens: ["selected-cask"]).map(&:token)).to eq(["selected-cask"])
      end
    end

    test_each(%w[rb json].product([true, false])) do |(extension, tap_source_exists)|
      context "with a #{extension} cask and tap_source_exists set to #{tap_source_exists}" do
        before do
          ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"

          write_test_file(test_tap.cask_dir/"#{token}.rb", 'raise "untrusted cask evaluated"') if tap_source_exists

          dir = mktmpdir
          allow(described_class).to receive(:path).and_return(dir)
          setup_cask_metadata(dir, token, tap: test_tap, version: "1.0")
          casks_dir = dir/token/".metadata/1.0/20250101000000.000/Casks"
          (casks_dir/"#{token}.rb").write 'raise "untrusted installed cask evaluated"'
          (casks_dir/"#{token}.json").write("{}") if extension == "json"
        end

        after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

        it "lists untrusted installed casks" do
          expect(described_class.casks(tokens: [token]))
            .to contain_exactly(have_attributes(token:, installed_version: "1.0", tap: test_tap))
        end
      end
    end

    context "with an untrusted cask whose install receipt cannot be parsed" do
      before do
        ENV["HOMEBREW_REQUIRE_TAP_TRUST"] = "1"
        write_test_file(test_tap.cask_dir/"#{token}.rb", 'raise "untrusted cask evaluated"')

        dir = mktmpdir
        allow(described_class).to receive(:path).and_return(dir)
        setup_cask_metadata(dir, token, tap: test_tap, version: "1.0")
        (dir/token/".metadata"/AbstractTab::FILENAME).write("{")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "skips the cask" do
        expect(described_class.casks(tokens: [token])).to be_empty
      end
    end

    context "with a cask also installed under an old token" do
      before do
        tap = Tap.fetch("thirdparty", "foo")
        write_test_file(tap.cask_dir/"new-cask.rb", <<~RUBY)
          cask "new-cask" do
            version "2.0"
          end
        RUBY
        (tap.path/"cask_renames.json").write JSON.generate("old-cask" => "new-cask")
        tap.clear_cache
        Homebrew::Trust.trust!(:tap, tap.name)
        dir = mktmpdir
        allow(described_class).to receive(:path).and_return(dir)

        setup_cask_metadata(dir, "new-cask", tap:, version: "2.0")
        setup_cask_metadata(dir, "old-cask", tap:, version: "1.0")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "does not list the cask twice" do
        expect(described_class.casks.map(&:token)).to eq(["new-cask"])
      end
    end

    context "with a trusted tap that renamed a cask" do
      sig { returns(Tap) }
      let(:tap) { Tap.fetch("thirdparty", "foo") }

      before do
        write_test_file(tap.cask_dir/"example@dev.rb", <<~RUBY)
          cask "example@dev" do
            version "2.0"
          end
        RUBY
        (tap.path/"cask_renames.json").write JSON.generate("old-cask" => "example@dev")
        tap.clear_cache
        Homebrew::Trust.trust!(:tap, tap.name)
        allow(Tap).to receive(:to_a).and_return([tap])

        dir = mktmpdir
        allow(described_class).to receive(:path).and_return(dir)
        setup_cask_metadata(dir, "old-cask", tap:, version: "1.0")
        setup_cask_metadata(dir, "unrelated-cask", tap:, version: "1.0")
        allow(Cask::CaskLoader).to receive(:load_prefer_installed).and_call_original
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "finds a renamed installed sibling without loading unrelated casks", :aggregate_failures do
        expect(Cask::CaskLoader).not_to receive(:load_prefer_installed).with("unrelated-cask", anything)

        cask = Cask::Cask.new("example") { version "1.0" }
        expect(Cask::Info.installed_section_rows(cask).map(&:name)).to eq(["thirdparty/foo/example@dev"])
      end
    end

    context "with an untrusted tap and an ambiguous cask" do
      sig { returns(String) }
      let(:token) { "ambiguous-untrusted-cask" }

      before do
        taps = [Tap.fetch("thirdparty", "foo"), Tap.fetch("thirdparty", "bar")]
        taps.each do |tap|
          cask_path = tap.cask_dir/"#{token}.rb"
          cask_path.dirname.mkpath
          cask_path.write <<~RUBY
            cask "#{token}" do
              version "2.0"
            end
          RUBY
        end
        dir = mktmpdir
        allow(described_class).to receive(:path).and_return(dir)

        setup_cask_metadata(dir, token, version: "1.0")
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "loads the installed version" do
        casks = described_class.casks
        expect([casks.map(&:token), casks.first&.installed_version]).to eq([[token], "1.0"])
      end
    end
  end

  describe ".migrate_caskfile_to_json" do
    sig { returns(Pathname) }
    let(:caskroom) { mktmpdir/"Caskroom" }

    before { allow(described_class).to receive(:path).and_return(caskroom) }

    sig { params(token: String, contents: String, extension: String).returns(Pathname) }
    def write_installed_caskfile(token, contents, extension: "rb")
      caskfile = caskroom/token/".metadata/1.0/20250101000000.000/Casks/#{token}.#{extension}"
      caskfile.dirname.mkpath
      caskfile.write(contents)
      caskfile
    end

    sig { params(token: String, artifacts: T::Array[T::Hash[String, T.untyped]]).void }
    def write_receipt(token, artifacts)
      (caskroom/token/".metadata/INSTALL_RECEIPT.json").write JSON.pretty_generate({
        "source"              => { "version" => "1.0" },
        "uninstall_artifacts" => artifacts,
      })
    end

    context "when a Ruby caskfile is unreadable" do
      sig { returns(String) }
      def token = "unreadable"

      sig { returns(Pathname) }
      let!(:caskfile) { write_installed_caskfile(token, "this is not Ruby") }

      it "uses receipt metadata" do
        write_receipt(token, [{ "app" => ["Unreadable.app"] }])

        described_class.migrate_caskfile_to_json(caskfile)

        json_caskfile = caskfile.sub_ext(".json")
        migrated_cask = Cask::CaskLoader.load_from_installed_caskfile(json_caskfile)
        expect([
          caskfile.exist?,
          JSON.parse(json_caskfile.read),
          migrated_cask.version.to_s,
          migrated_cask.artifacts_list(uninstall_only: true),
        ]).to eq([
          false,
          {},
          "1.0",
          [{ app: ["Unreadable.app"] }],
        ])
      end
    end

    context "with an installed JSON caskfile" do
      sig { returns(String) }
      def token = "current"

      sig { params(json: String).returns(String) }
      def migrate(json)
        caskfile = write_installed_caskfile(token, json, extension: "json")
        write_receipt(token, [{ "app" => ["Current.app"] }])
        described_class.migrate_caskfile_to_json(caskfile)
        caskfile.read
      end

      it "does not rewrite one with only the staged source path of the URL" do
        json = '{"url_specs":{"only_path":"current"}}'

        expect(migrate(json)).to eq(json)
      end

      it "removes data that the receipt or path provides" do
        expect(JSON.parse(migrate('{"homepage":"https://brew.sh"}'))).to eq({})
      end
    end

    context "with reordered receipt artifacts" do
      sig { returns(String) }
      def token = "reordered-artifacts"

      sig { returns(Pathname) }
      let!(:caskfile) do
        write_installed_caskfile(token, <<~RUBY)
          cask "#{token}" do
            version "1.0"
            font "Font0.ttf"
            font "Font1.ttf"
            font "Font2.ttf"
            font "Font3.ttf"
            font "Font4.ttf"
            font "Font5.ttf"
            font "Font6.ttf"
            font "Font7.ttf"
          end
        RUBY
      end

      it "treats the artifacts as equivalent" do
        artifacts = Array.new(8) { |i| { "font" => ["Font#{i}.ttf"] } }
        write_receipt(token, artifacts)

        described_class.migrate_caskfile_to_json(caskfile)

        json_caskfile = caskfile.sub_ext(".json")
        expect([caskfile.exist?, JSON.parse(json_caskfile.read)]).to eq([false, {}])
      end
    end

    context "when the migrated artifacts differ" do
      sig { returns(Pathname) }
      subject(:caskfile) do
        write_installed_caskfile("changed-artifacts", <<~RUBY)
          cask "changed-artifacts" do
            version "1.0"
            font "Duplicate.ttf"
            font "Duplicate.ttf"
          end
        RUBY
      end

      sig { returns(String) }
      let!(:original_contents) { caskfile.read }

      sig { returns(Pathname) }
      def json_caskfile = caskfile.sub_ext(".json")

      before do
        migrated_cask = instance_double(Cask::Cask, version: "1.0", artifacts_list: [{ font: ["Duplicate.ttf"] }])
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).with(json_caskfile, api_fallback: false)
                                                                         .and_return(migrated_cask)
      end

      it "restores the original metadata", :aggregate_failures do
        expect { described_class.migrate_caskfile_to_json(caskfile) }.to raise_error(
          RuntimeError, "migrated Cask metadata differs from the original after preserving version and artifacts"
        )
        expect(caskfile.read).to eq(original_contents)
        expect(json_caskfile).not_to exist
      end
    end

    context "when a Ruby caskfile contains a removed method" do
      sig { returns(String) }
      def token = "removed-method"

      sig { returns(Pathname) }
      let!(:caskfile) do
        write_installed_caskfile(token, <<~RUBY)
          cask "#{token}" do
            version "1.0"
            appcast "https://example.com/appcast.xml"
            app "Old.app"
          end
        RUBY
      end

      before do
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with(token).and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new(token) { app "Current.app" }),
        )
      end

      it "uses API metadata" do
        described_class.migrate_caskfile_to_json(caskfile)

        expect(JSON.parse(caskfile.sub_ext(".json").read)).to eq({ "artifacts" => [{ "app" => ["Current.app"] }] })
      end
    end

    context "when a Ruby caskfile contains a deprecated method" do
      sig { returns(String) }
      def token = "deprecated-method"

      sig { returns(Pathname) }
      let(:caskfile) do
        write_installed_caskfile(token, <<~RUBY)
          cask "#{token}" do
            version "1.0"
            app "Old.app"
          end
        RUBY
      end

      before do
        allow(Cask::CaskLoader).to receive(:from_path)
          .with(caskfile)
          .and_raise(MethodDeprecatedError.new)
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with(token).and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new(token) { app "Current.app" }),
        )
      end

      it "uses API metadata" do
        described_class.migrate_caskfile_to_json(caskfile)

        expect(JSON.parse(caskfile.sub_ext(".json").read)).to eq({ "artifacts" => [{ "app" => ["Current.app"] }] })
      end
    end

    context "with a receipt-less third-party cask" do
      sig { returns(String) }
      def token = "third-party"

      sig { returns(Pathname) }
      let(:caskfile) { write_installed_caskfile(token, "{}", extension: "json") }

      before do
        tap = Tap.fetch("thirdparty", "foo")
        caskfile
        cask_path = tap.cask_dir/"#{token}.rb"
        cask_path.dirname.mkpath
        cask_path.write <<~RUBY
          cask "#{token}" do
            version "2.0"
            app "Third Party.app"
          end
        RUBY
        Homebrew::Trust.trust!(:tap, tap.name)
        allow(Homebrew::EnvConfig).to receive(:no_install_from_api?).and_return(false)
      end

      after { FileUtils.rm_rf HOMEBREW_TAP_DIRECTORY/"thirdparty" }

      it "uses tap metadata instead of the API", :trust_store do
        allow(Homebrew::API).to receive_messages(cask_token?: false, cask_renames: {})

        described_class.migrate_caskfile_to_json(caskfile)

        expect(JSON.parse(caskfile.read)).to eq({ "artifacts" => [{ "app" => ["Third Party.app"] }] })
      end
    end

    it "preserves artifacts when the install receipt is empty" do
      token = "empty-receipt"
      caskfile = write_installed_caskfile(token, <<~RUBY)
        cask "#{token}" do
          version "1.0"
          app "Empty Receipt.app"
        end
      RUBY
      (caskroom/token/".metadata/INSTALL_RECEIPT.json").write("")

      described_class.migrate_caskfile_to_json(caskfile)

      expect(JSON.parse(caskfile.sub_ext(".json").read)).to eq({
        "artifacts" => [{ "app" => ["Empty Receipt.app"] }],
      })
    end

    context "with malformed installed JSON" do
      sig { returns(String) }
      def token = "malformed-json"

      sig { returns(Pathname) }
      let!(:caskfile) { write_installed_caskfile(token, "{", extension: "json") }

      before do
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with(token).and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new(token) { app "Current.app" }),
        )
      end

      it "replaces the file using API metadata" do
        described_class.migrate_caskfile_to_json(caskfile)

        expect(JSON.parse(caskfile.read)).to eq({ "artifacts" => [{ "app" => ["Current.app"] }] })
      end
    end

    context "when the migrated JSON differs from the recovered cask" do
      sig { returns(String) }
      def token = "differing-json"

      sig { returns(Pathname) }
      let!(:caskfile) { write_installed_caskfile(token, "{", extension: "json") }

      before do
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with(token).and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new(token) { app "Current.app" }),
        )
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).and_call_original
        allow(Cask::CaskLoader).to receive(:load_from_installed_caskfile).with(caskfile, api_fallback: false)
                                                                         .and_return(Cask::Cask.new(token))
      end

      it "restores the original JSON", :aggregate_failures do
        expect { described_class.migrate_caskfile_to_json(caskfile) }.to raise_error(
          RuntimeError, "migrated Cask metadata differs from the original after preserving version and artifacts"
        )
        expect(caskfile.read).to eq("{")
      end
    end

    context "with invalid installed artifact data" do
      sig { returns(String) }
      def token = "invalid-artifacts"

      sig { returns(Pathname) }
      let!(:caskfile) do
        write_installed_caskfile(token, JSON.generate({ "artifacts" => ["invalid"] }), extension: "json")
      end

      before do
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).and_call_original
        allow(Cask::CaskLoader::FromAPILoader).to receive(:try_new).with(token).and_return(
          instance_double(Cask::CaskLoader::FromAPILoader, load: Cask::Cask.new(token) { app "Current.app" }),
        )
      end

      it "replaces the file using API metadata" do
        described_class.migrate_caskfile_to_json(caskfile)

        expect(JSON.parse(caskfile.read)).to eq({ "artifacts" => [{ "app" => ["Current.app"] }] })
      end
    end

    it "keeps intentional empty artifacts in installed JSON", :aggregate_failures do
      caskfile = write_installed_caskfile("stage-only", JSON.generate({ "artifacts" => [] }), extension: "json")
      expect(Cask::CaskLoader::FromAPILoader).not_to receive(:try_new)

      described_class.migrate_caskfile_to_json(caskfile)

      expect(JSON.parse(caskfile.read)).to eq({ "artifacts" => [] })
    end

    it "does not mark unavailable artifacts as intentionally empty" do
      token = "removed-cask"
      caskfile = write_installed_caskfile(token, "{}", extension: "json")
      allow(Homebrew::API).to receive_messages(cask_token?: false, cask_renames: {})

      described_class.migrate_caskfile_to_json(caskfile)

      expect(JSON.parse(caskfile.read)).to eq({})
    end
  end

  describe ".corrupt_cask_dirs" do
    it "returns tokens for directories without valid caskfiles" do
      Dir.mktmpdir do |dir|
        allow(described_class).to receive(:path).and_return(Pathname(dir))
        (Pathname(dir)/"corrupt-cask"/"1.0").mkpath
        casks_dir = (Pathname(dir)/"installed-cask"/".metadata"/"1.0"/"0"/"Casks")
        casks_dir.mkpath
        FileUtils.touch casks_dir/"installed-cask.rb"

        expect(described_class.corrupt_cask_dirs).to eq(["corrupt-cask"])
      end
    end

    it "returns empty array when all directories have valid caskfiles" do
      Dir.mktmpdir do |dir|
        allow(described_class).to receive(:path).and_return(Pathname(dir))
        casks_dir = (Pathname(dir)/"installed-cask"/".metadata"/"1.0"/"0"/"Casks")
        casks_dir.mkpath
        FileUtils.touch casks_dir/"installed-cask.rb"

        expect(described_class.corrupt_cask_dirs).to be_empty
      end
    end

    it "returns empty array when caskroom is empty" do
      Dir.mktmpdir do |dir|
        allow(described_class).to receive(:path).and_return(Pathname(dir))

        expect(described_class.corrupt_cask_dirs).to be_empty
      end
    end
  end
end
