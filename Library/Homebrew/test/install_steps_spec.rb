# typed: true
# frozen_string_literal: true

require "utils/output"

require "install_steps"
require "api/formula_struct"
require "cask/quarantine"
require "formulary"
require "macho"

class InstallStepsTestRunner < Homebrew::InstallSteps::Runner
  sig { params(step: Homebrew::InstallSteps::Step).void }
  def file_step(step)
    run_file_step(step)
  end
end

RSpec.describe Homebrew::InstallSteps do
  sig { returns(Pathname) }
  def root = Pathname(TEST_TMPDIR)/"install-steps"
  sig { returns(Object) }
  let(:context) do
    root_path = root
    Class.new do
      define_method(:prefix) { root_path/"prefix" }
      define_method(:bin) { root_path/"prefix/bin" }
      define_method(:libexec) { root_path/"prefix/libexec" }
      define_method(:var) { root_path/"var" }
      define_method(:staged_path) { root_path/"stage" }
    end.new
  end

  before do
    FileUtils.rm_rf root
  end

  after do
    FileUtils.rm_rf root
  end

  around do |example|
    with_env(HOMEBREW_GITHUB_ACTIONS: nil) do
      example.run
    end
  end

  def api_formula(name, version)
    formula_struct = Homebrew::API::FormulaStruct.from_hash({
      "desc"                 => "API formula",
      "homepage"             => "https://example.com",
      "license"              => "MIT",
      "ruby_source_checksum" => "checksum",
      "stable_present"       => true,
      "stable_url_args"      => ["https://example.com/#{name}-#{version}.tar.gz", {}],
      "stable_version"       => version,
    })
    api_source = formula_struct.serialize
    formula_class = Formulary.load_formula_from_struct!(
      name,
      Homebrew::API::FormulaStruct.deserialize(api_source),
      api_source:,
      tap_git_head: "",
      flags:        [],
      internal_api: true,
    )
    formula_class.new(name, root/"#{name}.rb", :stable)
  end

  def create_executable(path)
    path.dirname.mkpath
    path.write ""
    path.chmod 0755
  end

  describe ".change_dylib_id" do
    let!(:dylib) { root/"lib/libfoo.1.dylib" }

    let!(:source) { root/"lib/libfoo.dylib" }

    before do
      dylib.dirname.mkpath
      dylib.write "Mach-O"
      dylib.chmod 0444
      FileUtils.ln_s dylib, source
      allow(Hardware::CPU).to receive(:arm?).and_return(true)
    end

    specify "changes the resolved dylib ID and restores its mode", :aggregate_failures do
      expect(MachO::Tools).to receive(:change_dylib_id).with(dylib, "@rpath/libfoo.1.dylib")
      expect(MachO).to receive(:codesign!).with(dylib)

      described_class.change_dylib_id source, "@rpath/libfoo.1.dylib", resolve_source: true

      expect(dylib.stat.mode & 0777).to eq(0444)
    end
  end

  context "with directory, touch, move and symlink steps" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var, default_source_base: :staged_path,
                                                default_target_base: :staged_path) do
        mkdir_p "log/example"
        touch "state/marker", base: :prefix
        move "move-source", "move-target"
        symlink "move-target", "linked-target", source_base: :relative
      end

      (root/"stage").mkpath
      (root/"stage/move-source").write "moved"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "runs all four steps", :aggregate_failures do
      expect(root/"var/log/example").to be_a_directory
      expect(root/"prefix/state/marker").to exist
      expect(root/"stage/move-target").to exist
      expect(root/"stage/linked-target").to be_a_symlink
      expect((root/"stage/linked-target").readlink).to eq(Pathname("move-target"))
    end
  end

  context "with missing parent directories" do
    let(:paths) do
      (root/"prefix").mkpath
      steps = Homebrew::InstallSteps::DSL.build(default_base: :prefix) do
        mkdir_p "one"
        mkdir_p "two/three"
      end

      Homebrew::InstallSteps::Runner.new(context:).sandbox_write_paths(steps)
    end

    specify "creates directories only where the parent exists" do
      expect(paths).to contain_exactly(root/"prefix/one", root/"prefix/two")
    end
  end

  context "with missing inreplace and change_dylib_id paths" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :prefix, default_source_base: :prefix) do
        inreplace "subdir/file.txt", "a", "b"
        change_dylib_id "lib/libfoo.dylib", "lib/libbar.dylib"
      end
    end

    specify "allows sandbox writes only to the parent" do
      expect(Homebrew::InstallSteps::Runner.new(context:).sandbox_write_paths(steps))
        .to contain_exactly(root/"prefix/subdir", root/"prefix/lib")
    end
  end

  context "with existing inreplace and change_dylib_id paths" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :prefix, default_source_base: :prefix) do
        inreplace "subdir/file.txt", "a", "b"
        change_dylib_id "lib/libfoo.dylib", "lib/libbar.dylib"
      end
    end

    before do
      (root/"prefix/subdir").mkpath
      (root/"prefix/subdir/file.txt").write "a"
      (root/"prefix/lib").mkpath
      (root/"prefix/lib/libfoo.dylib").write "Mach-O"
    end

    specify "restricts sandbox writes to the files" do
      expect(Homebrew::InstallSteps::Runner.new(context:).sandbox_write_paths(steps))
        .to contain_exactly(root/"prefix/subdir/file.txt", root/"prefix/lib/libfoo.dylib")
    end
  end

  context "without loading formula source" do
    before do
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      write_test_file(HOMEBREW_PREFIX/"etc/test-source/cert.pem", "certificate")
      steps = Homebrew::InstallSteps::DSL.build(default_target_base: :prefix) do
        symlink "cert.pem", "cert.pem", source_base: :formula_pkgetc, source_formula: "example/tap/test-source"
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "resolves formula configuration paths" do
      expect(root/"prefix/cert.pem").to be_a_symlink
    end
  end

  context "with an explicit Mach-O dylib ID" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :prefix) do
        on_macos do
          change_dylib_id "lib/libfoo.dylib", "{{HOMEBREW_PREFIX}}/opt/foo/lib/libfoo.1.dylib", resolve_source: true
        end
      end
    end

    specify "changes the ID" do
      allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_macos?).and_return(true)
      expect(described_class).to receive(:change_dylib_id)
        .with(root/"prefix/lib/libfoo.dylib", "#{HOMEBREW_PREFIX}/opt/foo/lib/libfoo.1.dylib", resolve_source: true)

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end
  end

  context "with multiple sources matched by a glob" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :prefix,
                                                default_target_base: :prefix) do
        symlink "share/man/*.1", "share/man/man1", source_glob: true, overwrite: true
      end

      (root/"prefix/share/man/man1").mkpath
      (root/"prefix/share/man/tool.1").write "tool"
      (root/"prefix/share/man/other.1").write "other"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "links each source into the directory", :aggregate_failures do
      expect(root/"prefix/share/man/man1/tool.1").to be_a_symlink
      expect(root/"prefix/share/man/man1/other.1").to be_a_symlink
    end
  end

  specify "runs mkdir without creating parent directories" do
    steps = [{
      "type" => "mkdir",
      "path" => {
        "base" => "var",
        "path" => "missing-parent/example",
      },
    }]

    expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }.to raise_error(Errno::ENOENT)
  end

  specify "runs mkdir_p recursively", :aggregate_failures do
    steps = Homebrew::InstallSteps::DSL.build(default_base: :var) { mkdir_p "nested/example" }

    expect(steps).to include("type" => "mkdir_p", "path" => { "base" => "var", "path" => "nested/example" })

    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect(root/"var/nested/example").to be_a_directory
  end

  context "with API steps" do
    let(:steps) do
      [
        {
          type: :mkdir_p,
          path: {
            base: :var,
            path: "nested/example",
          },
        },
        {
          type:                 :delete_keychain_certificate,
          name:                 "NodeMITMProxyCA",
          matching_certificate: "~/Library/Application Support/betwixt/ssl/certs/ca.pem",
        },
        {
          type:        :set_permissions,
          paths:       ["Example.app"],
          permissions: "0755",
        },
        {
          type:  :set_ownership,
          paths: [{ base: :staged_path, path: "Example.app" }],
          user:  :root,
          group: :wheel,
        },
      ]
    end

    let(:expected) do
      [
        {
          "type" => "mkdir_p",
          "path" => {
            "base" => "var",
            "path" => "nested/example",
          },
        },
        {
          "type"                 => "delete_keychain_certificate",
          "name"                 => "NodeMITMProxyCA",
          "matching_certificate" => {
            "path" => "~/Library/Application Support/betwixt/ssl/certs/ca.pem",
          },
        },
        {
          "type"        => "set_permissions",
          "paths"       => [{ "path" => "Example.app" }],
          "permissions" => "0755",
        },
        {
          "type"  => "set_ownership",
          "paths" => [{
            "base" => "staged_path",
            "path" => "Example.app",
          }],
          "user"  => "root",
          "group" => "wheel",
        },
      ]
    end

    specify "normalises API step keys and values" do
      expect(Homebrew::InstallSteps::DSL.normalise_steps(steps)).to eq(expected)
    end
  end

  context "with canonical and shorthand DSL calls" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build do
        symlink_tree "source", "target"
        symlink_children "source", "target"
        write_file "config", "content"
        update_gdk_pixbuf_loaders_cache
        update_gtk_icon_cache
        delete_keychain_certificates "Example", fingerprint_of: "certificate"
        symlink "source", "target", overwrite: true, remove_on_uninstall: true
        init_data_dir "data", using: :postgresql
      end
    end

    specify "keeps canonical DSL calls compatible with shipped API values", :aggregate_failures do
      expect(steps.map { |step| step.fetch("type") }).to eq(
        %w[link_dir link_children write gdk_pixbuf_query_loaders gtk_update_icon_cache
           delete_keychain_certificate symlink init_data_dir],
      )
      expect(steps.fetch(2)).to include("content" => "content", "overwrite" => true)
      expect(steps.fetch(5)).to include("matching_certificate" => { "path" => "certificate" })
      expect(steps.fetch(6)).to include("force" => true, "uninstall" => true)
      expect(steps.fetch(7)).to include("using" => "postgresql_initdb")
    end
  end

  context "for compatibility" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build do
        mkdir "directory"
        mv "source", "target"
        move_children "source", "target"
        ln_sf "source", "target"
        link_dir "source", "target"
        link_children "source", "target"
        write "config", "content"
        gio_querymodules
        gdk_pixbuf_query_loaders
        gtk_update_icon_cache
        delete_keychain_certificate "Example"
      end
    end

    before { allow(Utils::Output).to receive(:odeprecated) }

    specify "keeps shipped step names serialisable" do
      expect(steps.map { |step| step.fetch("type") }).to eq(%w[
        mkdir move move_children symlink link_dir link_children write gio_querymodules
        gdk_pixbuf_query_loaders gtk_update_icon_cache delete_keychain_certificate
      ])
    end
  end

  context "with a versioned formula and cask context" do
    let(:versioned_context) do
      root_path = root
      Class.new do
        define_method(:prefix) { root_path/"prefix" }
        define_method(:name) { "example" }
        define_method(:token) { "example-cask" }
        define_method(:version) { Version.new("1.2.3") }
      end.new
    end

    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :prefix) do
        write_file "config.ini", <<~EOS
          prefix = {{prefix}}
          cellar = {{HOMEBREW_PREFIX}}
          legacy = {{name}}
          formula = {{formula_name}}
          cask = {{token}}
          series = {{version.major_minor}} ({{version}})
          literal = {{unknown}} {single}
        EOS
      end
    end

    before { Homebrew::InstallSteps::Runner.new(context: versioned_context).run(steps) }

    specify "expands a scoped set of content tokens and leaves others verbatim", :aggregate_failures do
      written = (root/"prefix/config.ini").read
      expected = [
        "prefix = #{root}/prefix",
        "cellar = #{HOMEBREW_PREFIX}",
        "legacy = example",
        "formula = example",
        "cask = example-cask",
        "series = 1.2 (1.2.3)",
        "literal = {{unknown}} {single}",
      ]
      expect(written).to include(*expected)
    end
  end

  context "with a cask arch token" do
    before do
      context.define_singleton_method(:arch) { "-m1" }
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "arch", "example#{arch}.app", append_newline: true
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "expands the token" do
      expect((root/"var/arch").read).to eq("example-m1.app\n")
    end
  end

  context "without a matching value" do
    before do
      context.define_singleton_method(:arch) { nil }
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "arch", "example{{arch}}.app", append_newline: true
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "expands the cask arch token to an empty string" do
      expect((root/"var/arch").read).to eq("example.app\n")
    end
  end

  specify "leaves the arch token verbatim for a context without an arch" do
    steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
      write_file "arch", "example{{arch}}.app", append_newline: true
    end

    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect((root/"var/arch").read).to eq("example{{arch}}.app\n")
  end

  context "with formula and cask identity tokens" do
    before do
      context.define_singleton_method(:name) { "example-formula" }
      context.define_singleton_method(:token) { "example-cask" }
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "identity", "#{formula_name}:#{token}", append_newline: true
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "expands the tokens" do
      expect((root/"var/identity").read).to eq("example-formula:example-cask\n")
    end
  end

  context "with an existing file" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "config/example.conf", "replacement"
        write_file "empty", ""
      end

      (root/"var/config").mkpath
      (root/"var/config/example.conf").write "old\n"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "replaces the file with the exact content" do
      expect([(root/"var/config/example.conf").read, (root/"var/empty").read]).to eq(["replacement", ""])
    end
  end

  context "without replacing existing files" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "existing", "replacement", overwrite: false, append_newline: true
        write_file "missing", "new", overwrite: false, append_newline: true
      end

      (root/"var").mkpath
      (root/"var/existing").write "original\n"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "can append a newline" do
      expect([(root/"var/existing").read, (root/"var/missing").read]).to eq(["original\n", "new\n"])
    end
  end

  context "with meaningful blank values" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        inreplace "remove.txt", "remove", ""
        run "helper", args: [""], env: { "EMPTY" => "" }
      end
    end

    before do
      (root/"var").mkpath
      (root/"var/remove.txt").write "remove"
    end

    specify "preserves the values", :aggregate_failures do
      command = class_double(SystemCommand)
      expect(command).to receive(:run)
        .with("helper", args: [""], sudo: false, env: { "EMPTY" => "" }, input: [], must_succeed: true,
                        print_stdout: false, print_stderr: true, chdir: nil)

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)

      expect((root/"var/remove.txt").read).to be_empty
    end
  end

  context "with runtime defaults" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base:        :staged_path,
                                        default_source_base: :staged_path,
                                        default_target_base: :staged_path) do
        copy "source", "target"
        symlink "source", "target"
        write_file "config", "content", overwrite: false, append_newline: true
        set_ownership "Example.app"
        terminate_process "Example"
      end
    end

    specify "omits install step defaults" do
      expect(steps).to all(satisfy { |step|
        !step.keys.intersect?(%w[attempts force group match overwrite uninstall])
      })
    end
  end

  context "with a default config file" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "config/new.conf", "fresh", overwrite: false, append_newline: true
        write_file "config/kept.conf", "default", overwrite: false, append_newline: true
        write_file "config/replaced.conf", "default", append_newline: true
      end

      (root/"var/config").mkpath
      (root/"var/config/kept.conf").write "user edit"
      (root/"var/config/replaced.conf").write "user edit"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "writes the file and preserves existing ones", :aggregate_failures do
      expect((root/"var/config/new.conf").read).to eq("fresh\n")
      expect((root/"var/config/kept.conf").read).to eq("user edit")
      expect((root/"var/config/replaced.conf").read).to eq("default\n")
    end
  end

  context "with conditions shared by a scope" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        unless_path_exists "initialised" do
          mkdir_p "initialised"
          touch "initialised/marker"
        end
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "snapshots the conditions" do
      expect(root/"var/initialised/marker").to exist
    end
  end

  context "with concatenated step lists" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        if_path_exists "missing" do
          touch "unexpected"
        end
      end
      steps.concat(
        Homebrew::InstallSteps::DSL.build(default_base: :var) do
          if_path_exists "existing" do
            touch "matched"
          end
        end,
      )
      (root/"var/existing").mkpath

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "keeps guard snapshots separate" do
      expect(root/"var/matched").to exist
    end
  end

  context "with a simulated platform" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        on_macos { touch "macos" }
        on_linux { touch "linux" }
      end
    end

    specify "runs only matching steps" do
      expect([:macos, :linux].to_h do |os|
        FileUtils.rm_rf root/"var"
        Homebrew::SimulateSystem.with(os:) { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
        [os, [(root/"var/macos").exist?, (root/"var/linux").exist?]]
      end).to eq(macos: [true, false], linux: [false, true])
    end
  end

  specify "copies paths" do
    steps = Homebrew::InstallSteps::DSL.build(default_base: :var, default_source_base: :staged_path,
                                              default_target_base: :var) { copy "source.txt", "copied.txt" }

    (root/"stage").mkpath
    (root/"stage/source.txt").write "copied"

    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect((root/"var/copied.txt").read).to eq("copied")
  end

  context "with existing copy destinations" do
    let!(:rejecting_steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path,
                                        default_target_base: :var) do
        copy "source.txt", "copied.txt", overwrite: false
      end
    end

    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path, default_target_base: :var) do
        copy "source.txt", "copied.txt"
      end
    end

    before do
      (root/"stage").mkpath
      (root/"var").mkpath
      (root/"stage/source.txt").write "replacement"
      (root/"var/copied.txt").write "existing"
    end

    specify "replaces by default and can reject replacement", :aggregate_failures do
      runner = InstallStepsTestRunner.new(context:)

      expect { runner.file_step(rejecting_steps.fetch(0)) }.to raise_error(Errno::EEXIST)

      runner.file_step(steps.fetch(0))
      expect((root/"var/copied.txt").read).to eq("replacement")
    end
  end

  context "when copying files" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path, default_target_base: :var) do
        copy "source.txt", "copied.txt"
      end
      (root/"stage").mkpath
      (root/"var").mkpath
      (root/"stage/source.txt").write "replacement"
      (root/"var/linked.txt").write "original"
      File.symlink "linked.txt", root/"var/copied.txt"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "replaces symlink destinations" do
      expect([(root/"var/copied.txt").symlink?, (root/"var/copied.txt").read, (root/"var/linked.txt").read])
        .to eq([false, "replacement", "original"])
    end
  end

  context "with legacy move steps" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path, default_target_base: :var) do
        move "source.txt", "target.txt"
      end
      (root/"stage").mkpath
      (root/"var").mkpath
      (root/"stage/source.txt").write "replacement"
      (root/"var/target.txt").write "existing"

      steps.fetch(0).delete("overwrite")
      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "preserves the replacement behaviour" do
      expect((root/"var/target.txt").read).to eq("replacement")
    end
  end

  context "when repeated" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path, default_target_base: :var) do
        move "source", "target"
      end
    end

    before do
      (root/"stage/source").mkpath
      (root/"stage/source/file").write "content"
    end

    specify "preserves a default move destination", :aggregate_failures do
      runner = Homebrew::InstallSteps::Runner.new(context:)

      runner.run(steps)
      expect { runner.run(steps) }.to raise_error(Errno::ENOENT)
      expect((root/"var/target/file").read).to eq("content")
    end
  end

  context "for single-source globs" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path, default_target_base: :var) do
        copy "*.txt", "copied.txt", source_glob: true
      end
    end

    specify "requires one match" do
      (root/"stage").mkpath
      (root/"stage/first.txt").write "first"
      (root/"stage/second.txt").write "second"

      expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
        .to raise_error(ArgumentError, /exactly one path/)
    end
  end

  specify "requires a match for literal glob sources" do
    steps = Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path, default_target_base: :var) do
      copy "missing.txt", "copied.txt", source_glob: true
    end

    expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
      .to raise_error(ArgumentError, /exactly one path/)
  end

  context "with overlapping move source globs" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path,
                                        default_target_base: :staged_path) do
        move "{WezTerm-*,WezTerm-*}/WezTerm.app", ".", source_glob: true
      end
    end

    specify "deduplicates the sources" do
      (root/"stage/WezTerm-nightly/WezTerm.app").mkpath

      Homebrew::InstallSteps::Runner.new(context:).run(steps)

      expect(root/"stage/WezTerm.app").to be_a_directory
    end
  end

  context "with removal globs" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        remove ["obsolete.txt", "obsolete-*"], recursive: true
      end

      (root/"var/obsolete-dir").mkpath
      (root/"var/obsolete.txt").write "obsolete"
      (root/"var/obsolete-dir/child").write "obsolete"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "expands globs and removes matching paths", :aggregate_failures do
      expect(root/"var/obsolete.txt").not_to exist
      expect(root/"var/obsolete-dir").not_to exist
    end
  end

  context "with filtered removals" do
    before do
      ENV["PATH"] = (root/"path-bin").to_s
      steps = Homebrew::InstallSteps::DSL.build do
        remove "links/*", base: :staged_path, symlink_target_contains: "wanted"
        remove "launcher", base: :search_path, content_contains: "owned marker"
      end

      (root/"stage/links").mkpath
      (root/"stage/links/wanted").make_symlink("/tmp/wanted-target")
      (root/"stage/links/kept").make_symlink("/tmp/other-target")
      (root/"path-bin").mkpath
      (root/"path-bin/launcher").write "owned marker"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "expands search paths and filters removals", :aggregate_failures do
      expect(root/"stage/links/wanted").not_to exist
      expect(root/"stage/links/kept").to be_a_symlink
      expect(root/"path-bin/launcher").not_to exist
    end
  end

  context "when requested" do
    before { require "cask/utils" }

    specify "uses elevated cask removal" do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) { remove "protected", sudo: true }
      (root/"var/protected").mkpath
      command = class_double(SystemCommand)
      expect(Cask::Utils).to receive(:gain_permissions_remove).with(root/"var/protected", command:)

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
    end
  end

  context "with literal and regular expression matches" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        inreplace "literal.txt", "before", "after"
        inreplace "pattern.txt", /before.+after/i, "replaced"
      end

      (root/"var").mkpath
      (root/"var/literal.txt").write "before"
      (root/"var/pattern.txt").write "BEFORE and AFTER"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "replaces both forms", :aggregate_failures do
      expect((root/"var/literal.txt").read).to eq("after")
      expect((root/"var/pattern.txt").read).to eq("replaced")
    end
  end

  context "with a matching path scope" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build do
        if_path_exists "{{var}}/{missing,conflict}" do
          warn "{{token}} conflict"
        end
      end
    end

    let(:named_context) { context }

    before do
      named_context.define_singleton_method(:name) { ["Example"] }
      named_context.define_singleton_method(:token) { "example" }
      (root/"var/conflict").mkpath
    end

    specify "warns inside the scope" do
      runner = Homebrew::InstallSteps::Runner.new(context: named_context)
      expect(runner).to receive(:opoo).with("example conflict")

      runner.run(steps)
    end
  end

  context "with serialised commands" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        run "helper", args: ["--path={{var}}"], base: :libexec, env: { "EXAMPLE" => "{{var}}/value" }
      end
    end

    specify "runs the commands" do
      command = class_double(SystemCommand)
      expect(command).to receive(:run)
        .with(root/"prefix/libexec/helper", args: ["--path=#{root}/var"], sudo: false,
                                             env: { "EXAMPLE" => "#{root}/var/value" }, input: [],
                                             must_succeed: true, print_stdout: false,
                                             print_stderr: true, chdir: nil)

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
    end
  end

  specify "serialises command environments as JSON objects" do
    steps = Homebrew::InstallSteps::DSL.build do
      run "helper", env: { "EXAMPLE" => "{{formula_name}}" },
                    writable_paths: ["Library/Application Support/Example"], writable_base: :home
    end

    expect(steps).to include(a_hash_including(
                               "type"           => "run",
                               "env"            => { "EXAMPLE" => "{{formula_name}}" },
                               "writable_paths" => [
                                 { "base" => "home", "path" => "Library/Application Support/Example" },
                               ],
                             ))
  end

  context "with serialised input and output paths" do
    let(:run_command) do
      receive(:run)
        .with(root/"prefix/bin/filter", args: [], sudo: false, env: {}, input: "input", must_succeed: true,
                                        print_stdout: false, print_stderr: true,
                                        chdir: root/"var/work")
        .and_return(result)
    end

    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        run "filter", base: :bin, stdin_path: "input.txt", stdout_path: "output.txt", chdir: "work"
      end
    end

    let(:result) { instance_double(SystemCommand::Result, stdout: "output", success?: true) }

    let(:command) { class_double(SystemCommand) }

    before do
      (root/"var/work").mkpath
      (root/"var/input.txt").write "input"
      result
    end

    specify "runs commands", :aggregate_failures do
      expect(command).to run_command

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)

      expect((root/"var/output.txt").read).to eq("output")
    end
  end

  context "with must_succeed set to false" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        run "helper", base: :libexec, must_succeed: false
      end
    end

    specify "allows a run step to fail", :aggregate_failures do
      expect(steps).to include(a_hash_including("type" => "run", "allow_failure" => true))

      command = class_double(SystemCommand)
      expect(command).to receive(:run)
        .with(root/"prefix/libexec/helper", args: [], sudo: false, env: {}, input: [], must_succeed: false,
                                             print_stdout: false, print_stderr: true, chdir: nil)

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
    end
  end

  context "when an ignored run step fails" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        run "filter", base: :bin, stdout_path: "output.txt", must_succeed: false
      end

      result = instance_double(SystemCommand::Result, success?: false)
      command = class_double(SystemCommand)
      allow(command).to receive(:run).and_return(result)

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
    end

    specify "does not write an output path" do
      expect(root/"var/output.txt").not_to exist
    end
  end

  context "with a process that resists termination" do
    subject(:run_command) do
      receive(:run!).with("/usr/bin/pkill", args: ["-f", "/Applications/Example.app"], sudo: false,
                                print_stdout: true, print_stderr: true)
                    .exactly(3)
                    .times
                    .and_raise(ErrorDuringExecution.new([], status: 1))
    end

    let!(:steps) do
      Homebrew::InstallSteps::DSL.build do
        terminate_process "/Applications/Example.app", match: :full, attempts: 3,
                                                         notices: ["Closing {{name}}"],
                                                         failure_message: "Unable to close {{name}}"
      end
    end

    let(:named_context) { context }

    let(:command) { class_double(SystemCommand) }

    let(:runner) { Homebrew::InstallSteps::Runner.new(context: named_context, command:) }

    before do
      named_context.define_singleton_method(:name) { "Example" }

      allow(runner).to receive(:sleep)
    end

    specify "can ignore the failure after retries", :aggregate_failures do
      expect(runner).to receive(:ohai).with("Closing Example")
      expect(runner).to receive(:opoo).with("Unable to close Example")
      expect(command).to run_command

      expect { runner.run(steps) }.not_to raise_error
    end
  end

  specify "rejects unknown process match modes" do
    expect do
      Homebrew::InstallSteps::DSL.build do
        terminate_process "Example", match: :prefix
      end
    end.to raise_error(ArgumentError, "terminate_process match must be :name or :full")
  end

  specify "rejects non-positive process termination attempts" do
    expect do
      Homebrew::InstallSteps::DSL.build do
        terminate_process "Example", attempts: 0
      end
    end.to raise_error(ArgumentError, "terminate_process attempts must be positive")
  end

  specify "uses killall for exact process names" do
    steps = Homebrew::InstallSteps::DSL.build { terminate_process "Example", must_succeed: true }

    command = class_double(SystemCommand)
    expect(command).to receive(:run!)
      .with("/usr/bin/killall", args: ["Example"], sudo: false, print_stdout: true, print_stderr: true)

    Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
  end

  context "unless already present" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        write_file "missing-newline", "value", append_newline: true
        write_file "has-newline", "value\n", append_newline: true
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "appends a trailing newline", :aggregate_failures do
      expect((root/"var/missing-newline").read).to eq("value\n")
      expect((root/"var/has-newline").read).to eq("value\n")
    end
  end

  specify "raises when a write step has missing content" do
    expect do
      Homebrew::InstallSteps::Runner.new(context:).run([{ "type" => "write", "path" => "config/new.conf" }])
    end.to raise_error(ArgumentError, /requires content/)
  end

  context "with database initialisation steps" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        init_data_dir "postgresql@16", using: :postgresql
        init_data_dir "postgresql@12", using: :postgresql, locale: "C"
        init_data_dir "mysql", using: :mysql
        init_data_dir "mysql", using: :mariadb
      end
    end

    let(:runner) { Homebrew::InstallSteps::Runner.new(context:) }

    let(:mysql_args) do
      [
        "--user=#{ENV.fetch("USER")}", "--basedir=#{root}/prefix", "--datadir=#{root}/var/mysql", "--tmpdir=/tmp"
      ]
    end

    let(:commands) do
      [
        [root/"prefix/bin/initdb", "--locale=en_US.UTF-8", "-E", "UTF-8", root/"var/postgresql@16"],
        [root/"prefix/bin/initdb", "--locale=C", "-E", "UTF-8", root/"var/postgresql@12"],
        [root/"prefix/bin/mysqld", "--initialize-insecure", *mysql_args],
        [root/"prefix/bin/mysql_install_db", "--verbose", *mysql_args],
      ]
    end

    it "runs the database initialisers in order" do
      commands.each { |args| expect(runner).to receive(:run_command).with(*args).ordered }
      runner.run(steps)
    end

    it "creates the database directories", :aggregate_failures do
      allow(runner).to receive(:run_command)
      runner.run(steps)

      expect(root/"var/postgresql@16").to be_a_directory
      expect(root/"var/postgresql@12").to be_a_directory
      expect(root/"var/mysql").to be_a_directory
    end
  end

  context "when installing versioned PostgreSQL", :aggregate_failures do
    let(:homebrew_prefix) { root/"homebrew-prefix" }
    let(:initdb_calls) { [] }

    before do
      stub_const("HOMEBREW_PREFIX", homebrew_prefix)
      versioned_context = instance_double(Formula, name: "postgresql@17", version: Version.new("17.5"),
                                          prefix: root/"prefix", bin: root/"prefix/bin", var: root/"var")
      %w[include lib share].each do |dir|
        (root/"prefix/#{dir}/postgresql/server").mkpath
        (root/"prefix/#{dir}/postgresql/server/extension.h").write dir
        (root/"prefix/#{dir}/postgresql/postgres.bki").write dir
        (root/"prefix/#{dir}/postgresql/.DS_Store").write ""
        (homebrew_prefix/dir/"postgresql@17/server").mkpath
        (homebrew_prefix/dir/"postgresql@17/server/local.h").write dir
      end
      (root/"prefix/share/postgresql/conflicting-path").write "source file"
      (homebrew_prefix/"share/postgresql@17/conflicting-path").mkpath
      (homebrew_prefix/"share/postgresql@17/conflicting-path/local").write "kept"
      create_executable(root/"prefix/bin/initdb")
      create_executable(root/"prefix/bin/pg_config")

      steps = Homebrew::InstallSteps::DSL.build(default_base: :var, default_source_base: :prefix) do
        symlink_tree "include/postgresql", "include/#{formula_name}"
        symlink_tree "lib/postgresql", "lib/#{formula_name}"
        symlink_tree "share/postgresql", "share/#{formula_name}"
        symlink_children "bin", suffix: "-#{version.major}"
        init_data_dir formula_name, using: :postgresql
      end

      runner = Homebrew::InstallSteps::Runner.new(context: versioned_context)
      allow(runner).to receive(:run_command) do |*args|
        share = homebrew_prefix/"share/postgresql@17"
        initdb_calls << { args:, directory: share.directory?, linked: (share/"postgres.bki").symlink? }
      end

      runner.run(steps)
    end

    it "links the shared data before running initdb" do
      expect(initdb_calls).to eq([{
        args:      [root/"prefix/bin/initdb", "--locale=en_US.UTF-8", "-E", "UTF-8", root/"var/postgresql@17"],
        directory: true,
        linked:    true,
      }])
    end

    test_each(%w[include lib share]) do |dir|
      it "merges #{dir} with the existing directory" do
        target = homebrew_prefix/dir/"postgresql@17"
        expect(target/"server").to be_a_directory
        expect(target/"server/local.h").to exist
        expect([target/"server/extension.h", target/"postgres.bki"]).to all(be_a_symlink)
        expect(target/".DS_Store").not_to exist
      end
    end

    it "preserves conflicting directories" do
      expect(homebrew_prefix/"share/postgresql@17/conflicting-path/local").to exist
    end

    it "links the versioned executables" do
      expect([homebrew_prefix/"bin/initdb-17", homebrew_prefix/"bin/pg_config-17"]).to all(be_a_symlink)
    end
  end

  context "when running in CI" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        init_data_dir "postgresql@16", using: :postgresql
      end
    end

    specify "skips data directory initialisers", :aggregate_failures do
      ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"

      runner = Homebrew::InstallSteps::Runner.new(context:)
      expect(runner).not_to receive(:run_command)

      runner.run(steps)

      expect(root/"var/postgresql@16").to be_a_directory
    end
  end

  context "when their marker exists" do
    let!(:steps) { Homebrew::InstallSteps::DSL.build(default_base: :var) { init_data_dir "mysql", using: :mysql } }

    before do
      (root/"var/mysql/mysql").mkpath
      (root/"var/mysql/mysql/general_log.CSM").write ""
    end

    specify "skips data directory initialisers", :aggregate_failures do
      runner = Homebrew::InstallSteps::Runner.new(context:)
      expect(runner).not_to receive(:run_command)

      runner.run(steps)

      expect(root/"var/mysql").to be_a_directory
    end
  end

  context "with unknown data directory initialisers" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        init_data_dir "unknown", using: :unknown_database
      end
    end

    specify "raises an error", :aggregate_failures do
      ENV["HOMEBREW_GITHUB_ACTIONS"] = "1"

      expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
        .to raise_error(ArgumentError, /unknown data directory initialiser/)
      expect(root/"var/unknown").not_to exist
    end
  end

  context "with named desktop and cache rebuild actions" do
    let(:commands) do
      {
        "opt/glib/bin/glib-compile-schemas"                  => HOMEBREW_PREFIX/"share/glib-2.0/schemas",
        "opt/glib/bin/gio-querymodules"                      => HOMEBREW_PREFIX/"lib/gio/modules",
        "opt/gdk-pixbuf/bin/gdk-pixbuf-query-loaders"        => "--update-cache",
        "opt/shared-mime-info/bin/update-mime-database"      => HOMEBREW_PREFIX/"share/mime",
        "opt/desktop-file-utils/bin/update-desktop-database" => HOMEBREW_PREFIX/"share/applications",
      }
    end

    let(:steps) do
      Homebrew::InstallSteps::DSL.build do
        compile_gsettings_schemas
        update_gio_modules_cache
        update_gdk_pixbuf_loaders_cache
        update_mime_database
        update_desktop_database
      end
    end

    before do
      stub_const("HOMEBREW_PREFIX", root/"homebrew")

      commands.each_key { |path| create_executable HOMEBREW_PREFIX/path }
      steps
    end

    specify "runs the actions", :aggregate_failures do
      runner = Homebrew::InstallSteps::Runner.new(context:)
      commands.each do |path, argument|
        expect(runner).to receive(:run_command).with(HOMEBREW_PREFIX/path, argument).ordered
      end

      runner.run(steps)
    end
  end

  specify "reports missing formula helper executables" do
    stub_const("HOMEBREW_PREFIX", root/"homebrew")
    steps = Homebrew::InstallSteps::DSL.build { compile_gsettings_schemas }

    expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
      .to raise_error(ArgumentError, %r{glib is missing required executable: .*/opt/glib/bin/glib-compile-schemas})
  end

  specify "dispatches GCC runtime configuration" do
    steps = Homebrew::InstallSteps::DSL.build { configure_gcc_runtime }

    runner = Homebrew::InstallSteps::Runner.new(context:)
    expect(runner).to receive(:run_configure_gcc_runtime)

    runner.run(steps)
  end

  def stub_linux_without_glibc
    allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_linux?).and_return(true)
    allow(Utils::Path).to receive(:formula_any_version_installed?).with("glibc").and_return(false)
    allow(Utils::Path).to receive(:formula_opt_lib).with("glibc").and_return(root/"glibc/lib")
  end

  context "with an existing GCC specs file" do
    subject(:runner) { Homebrew::InstallSteps::Runner.new(context:) }

    let(:libgcc) { root/"gcc/lib/gcc/15" }

    let(:crti) { write_test_file(root/"system/lib/crti.o", "crt") }

    let(:specs) { write_test_file(libgcc/"specs", "old specs") }

    let(:commands) do
      gcc = root/"prefix/bin/gcc-15"
      [
        [gcc, "-print-libgcc-file-name", "#{libgcc}/libgcc_s.so\n"],
        ["/usr/bin/cc", "-print-file-name=crti.o", "#{crti}\n"],
        [gcc, "-print-multiarch", "x86_64-linux-gnu\n"],
        [gcc, "-dumpspecs", original_specs],
      ]
    end

    def original_specs = "*link:\n+ %o \n"

    before do
      context.define_singleton_method(:name) { "gcc" }
      Pathname("#{specs}.orig").write "old original specs"

      stub_linux_without_glibc
      allow(runner).to receive(:context_version_major).and_return("15")
      commands.each do |command, flag, output|
        allow(runner).to receive(:run_command_output).with(command, flag).and_return(output)
      end
    end

    it "queries the GCC toolchain in order", :aggregate_failures do
      expect(runner).to receive(:context_version_major).and_return("15")
      commands.each do |command, flag, output|
        expect(runner).to receive(:run_command_output).with(command, flag).ordered.and_return(output)
      end
      runner.run(Homebrew::InstallSteps::DSL.build { configure_gcc_runtime })
    end

    it "updates the startup object link and removes stale specs", :aggregate_failures do
      expect(FileUtils).to receive(:ln_sf).with([crti.to_s], libgcc).and_call_original
      expect(FileUtils).to receive(:rm_f).with(["#{specs}.orig", specs]).and_call_original
      runner.run(Homebrew::InstallSteps::DSL.build { configure_gcc_runtime })
      expect(libgcc/"crti.o").to be_a_symlink
      expect((libgcc/"crti.o").readlink).to eq(crti)
    end

    it "backs up and updates the GCC specs", :aggregate_failures do
      runner.run(Homebrew::InstallSteps::DSL.build { configure_gcc_runtime })
      expect(Pathname("#{specs}.orig").read).to eq(original_specs)
      expect(specs.read).to include("%(homebrew_rpath)", "-idirafter /usr/include/x86_64-linux-gnu")
    end
  end

  context "with older GCC versions" do
    let(:libgcc) { root/"gcc/lib/gcc/9" }

    before do
      steps = Homebrew::InstallSteps::DSL.build { configure_gcc_runtime }

      libgcc.mkpath
      stub_linux_without_glibc
      runner = Homebrew::InstallSteps::Runner.new(context:)
      allow(runner).to receive_messages(context_version_major: "9", run_command_output: "#{libgcc}/libgcc_s.so\n")
      allow(runner).to receive(:run_command_output).with(anything, "-dumpspecs").and_return("*link:\n%o\n\n")

      runner.run(steps)
    end

    specify "writes specs that GCC older than 11 can read" do
      # GCC rejects a specs file with two blank lines in a row as malformed.
      expect((libgcc/"specs").read).not_to include("\n\n\n")
    end
  end

  specify "dispatches gzipped executable installation" do
    steps = Homebrew::InstallSteps::DSL.build { install_gzipped_executable "compressed.gz", "bin/executable" }

    runner = Homebrew::InstallSteps::Runner.new(context:)
    expect(runner).to receive(:run_install_gzipped_executable)

    runner.run(steps)
  end

  context "with a compressed executable" do
    let(:source) { root/"prefix/bin/executable.gz" }

    let(:stored_name) { source.dirname/"stored-name" }

    before do
      require "zlib"

      source.dirname.mkpath
      Zlib::GzipWriter.open(source.to_s) do |gzip|
        gzip.orig_name = "stored-name"
        gzip.write "executable"
      end

      stored_name.write "preserve"
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :prefix, default_target_base: :prefix) do
        install_gzipped_executable "bin/executable.gz", "bin/executable"
      end

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "installs a gzipped executable with a fixed mode", :aggregate_failures do
      target = root/"prefix/bin/executable"
      expect(target.read).to eq("executable")
      expect(target.stat.mode & 0777).to eq(0755)
      expect(source).not_to exist
      expect(stored_name.read).to eq("preserve")
    end
  end

  specify "dispatches glibc runtime configuration" do
    steps = Homebrew::InstallSteps::DSL.build { configure_glibc_runtime }

    runner = Homebrew::InstallSteps::Runner.new(context:)
    expect(runner).to receive(:run_configure_glibc_runtime)

    runner.run(steps)
  end

  context "with glibc and several locale settings" do
    let(:steps) { Homebrew::InstallSteps::DSL.build { configure_glibc_runtime } }

    let(:glibc_context) do
      instance_double(Formula, name: "glibc", prefix: root/"prefix",
                                              bin: root/"prefix/bin", lib: root/"prefix/lib",
                                              etc: root/"prefix/etc", share: root/"prefix/share")
    end

    let(:timezone_sources) { [Pathname("/etc/localtime"), Pathname("/usr/share/zoneinfo")] }

    let(:runner) { Homebrew::InstallSteps::Runner.new(context: glibc_context) }

    before do
      FileUtils.mkdir_p [root/"prefix/etc", root/"prefix/share"]
      ENV.delete_if { |key,| key == "HOMEBREW_LANG" || key == "LANG" || key.start_with?("LC_") }
      ENV.update("HOMEBREW_LANG" => "de_DE.utf8", "LANG" => "C", "LC_TIME" => "en_GB")

      allow_any_instance_of(Pathname).to receive(:exist?).and_wrap_original do |method, *args|
        timezone_sources.include?(method.receiver) || method.call(*args)
      end
      allow(runner).to receive(:run_command)
      allow(runner).to receive(:ohai)
    end

    it "installs the selected locales", :aggregate_failures do
      localedef = root/"prefix/bin/localedef"
      expect(runner).to receive(:ohai).with("Installing locale data for de_DE.utf8 en_GB en_US.UTF-8")
      [
        %w[-i de_DE -f UTF-8 de_DE.utf8],
        %w[-i en_GB en_GB],
        %w[-i en_US -f UTF-8 en_US.UTF-8],
      ].each { |args| expect(runner).to receive(:run_command).with(localedef, *args).ordered }

      runner.run(steps)

      expect(root/"prefix/lib/locale").to be_a_directory
    end

    it "links the system timezone data", :aggregate_failures do
      runner.run(steps)
      expect(root/"prefix/etc/localtime").to be_a_symlink.and have_attributes(readlink: timezone_sources.first)
      expect(root/"prefix/share/zoneinfo").to be_a_symlink.and have_attributes(readlink: timezone_sources.last)
    end
  end

  specify "dispatches Clang system configuration" do
    steps = Homebrew::InstallSteps::DSL.build { configure_clang_system }

    runner = Homebrew::InstallSteps::Runner.new(context:)
    expect(runner).to receive(:run_configure_clang_system)

    runner.run(steps)
  end

  context "with incomplete Clang configuration files" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build do
        configure_clang_system
      end
    end

    let(:clang_context) { context }

    let(:config_dir) { root/"prefix/etc/clang" }

    before do
      require "utils/clang"

      root_path = root
      clang_context.define_singleton_method(:etc) { root_path/"prefix/etc" }
      config_dir.mkpath
      (config_dir/"arm64-apple-darwin23.cfg").write ""
      (config_dir/"arm64-apple-macosx14.cfg").write ""
    end

    specify "repairs incomplete Clang system configuration" do
      macos_version = MacOSVersion.new("14")
      stub_const("MacOS", Module.new do
        define_singleton_method(:version) { macos_version }
      end)
      allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_macos?).and_return(true)
      allow(OS).to receive(:kernel_version).and_return(Version.new("23"))
      allow(Hardware::CPU).to receive(:arch).and_return(:arm64)
      expect(Utils::Clang).to receive(:write_system_config_files).with(
        config_dir:,
        macos_version:,
        kernel_version: "23",
        arch:           :arm64,
      )

      Homebrew::InstallSteps::Runner.new(context: clang_context).run(steps)
    end
  end

  describe "configures PHP" do
    def steps
      Homebrew::InstallSteps::DSL.build do
        configure_php
      end
    end

    def pear_prefix = root/"prefix/share/php@8.4/pear"
    let(:pecl_path) { (root/"homebrew")/"lib/php/pecl" }
    let(:ext_config_path) { (root/"homebrew")/"etc/php/8.4/conf.d/ext-opcache.ini" }
    let(:php_context) do
      root_path = root
      context.tap do |value|
        value.define_singleton_method(:name) { "php@8.4" }
        value.define_singleton_method(:version) { Version.new("8.4.1") }
        value.define_singleton_method(:pkgshare) { root_path/"prefix/share/php@8.4" }
        value.define_singleton_method(:opt_prefix) { root_path/"opt/php@8.4" }
        value.define_singleton_method(:etc) { root_path/"homebrew/etc" }
      end
    end
    let(:runner) { Homebrew::InstallSteps::Runner.new(context: php_context) }

    def opcache_so = root/"opt/php@8.4/lib/php/20240924/opcache.so"

    before do
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      (pear_prefix/".channels/.alias").mkpath
      (pear_prefix/".channels/pear.php.net.reg").write "channel"
      (pear_prefix/".channels/.alias/pear.txt").write "alias"
      (pear_prefix/".depdblock").write "lock"
      FileUtils.chmod 0700, [pear_prefix/".channels", pear_prefix/".channels/.alias"]
      FileUtils.chmod 0600, [pear_prefix/".channels/pear.php.net.reg", pear_prefix/".channels/.alias/pear.txt",
                             pear_prefix/".depdblock"]
      ((root/"homebrew")/"share").mkpath
      opcache_so.dirname.mkpath
      FileUtils.touch opcache_so
      File.symlink root/"missing-pecl", root/"prefix/pecl"
      allow(runner).to receive(:run_command_output)
        .with(root/"prefix/bin/php-config", "--extension-dir")
        .and_return("/usr/local/lib/php/20240924\n")
      allow(runner).to receive(:run_command)
    end

    it "configures PEAR and updates its channels", :aggregate_failures do
      expect(runner).to receive(:run_command)
        .with(root/"prefix/bin/pear", "config-set", "ext_dir", pecl_path/"20240924", "system")
        .ordered
      expect(runner).to receive(:run_command).with(root/"prefix/bin/pear", "update-channels").ordered
      runner.run(steps)
    end

    it "sets permissions on PEAR directories and metadata", :aggregate_failures do
      runner.run(steps)

      expect((pear_prefix/".channels").stat.mode & 0777).to eq(0755)
      expect((pear_prefix/".channels/.alias").stat.mode & 0777).to eq(0755)
      expect((pear_prefix/".channels/pear.php.net.reg").stat.mode & 0777).to eq(0644)
      expect((pear_prefix/".channels/.alias/pear.txt").stat.mode & 0777).to eq(0644)
    end

    it "updates the PEAR database and opcache configuration", :aggregate_failures do
      runner.run(steps)
      expect((pear_prefix/".depdblock").stat.mode & 0777).to eq(0644)
      expect((root/"homebrew")/"share/pear@8.4/.depdblock").to exist
      expect(ext_config_path.read).to eq <<~INI
        [opcache]
        zend_extension="#{root}/opt/php@8.4/lib/php/20240924/opcache.so"
      INI
    end

    it "links and creates the PECL extension directory", :aggregate_failures do
      runner.run(steps)
      expect(root/"prefix/pecl").to be_a_symlink
      expect((root/"prefix/pecl").readlink).to eq(pecl_path)
      expect(pecl_path/"20240924").to be_a_directory
    end

    specify "creates the conf.d directory for the unversioned formula", :aggregate_failures do
      php_context.define_singleton_method(:name) { "php" }
      opcache_so.delete

      runner.run(steps)

      expect(ext_config_path.dirname).to be_a_directory
      expect(ext_config_path).not_to exist
    end

    specify "does not configure opcache when it is built in", :aggregate_failures do
      opcache_so.delete

      runner.run(steps)

      expect(ext_config_path.dirname).to be_a_directory
      expect(ext_config_path).not_to exist
    end

    specify "only replaces the active opcache extension setting" do
      ext_config_path.dirname.mkpath
      ext_config_path.write <<~INI
        ; zend_extension=keep.so
          zend_extension = old.so
        description=zend_extension=also-keep
      INI

      runner.run(steps)

      expect(ext_config_path.read).to eq <<~INI
        ; zend_extension=keep.so
        zend_extension="#{root}/opt/php@8.4/lib/php/20240924/opcache.so"
        description=zend_extension=also-keep
      INI
    end

    specify "audits existing opcache extension settings" do
      ext_config_path.dirname.mkpath
      ext_config_path.write "[opcache]\n"

      expect { runner.run(steps) }.to raise_error(Utils::Inreplace::Error)
    end
  end

  context "with CPython and PyPy" do
    let!(:steps) do
      Homebrew::InstallSteps::DSL.build do
        bootstrap_cpython
        bootstrap_pypy abi_version: "3.10"
      end
    end

    specify "dispatches the appropriate bootstrap", :aggregate_failures do
      runner = Homebrew::InstallSteps::Runner.new(context:)
      expect(runner).to receive(:run_bootstrap_cpython).ordered
      expect(runner).to receive(:run_bootstrap_pypy).with("3.10").ordered

      runner.run(steps)
    end
  end

  context "when bootstrapping CPython 3.9" do
    subject(:python) { api_formula("python@3.9", "3.9.1") }

    let(:site_packages) { root/"homebrew/lib/python3.9/site-packages" }
    let(:site_packages_cellar) { root/"prefix/lib/python3.9/site-packages" }
    let(:commands) { [] }
    let(:wheels) do
      bundled = root/"prefix/lib/python3.9/ensurepip/_bundled"
      [
        bundled/"setuptools-1.0-py3-none-any.whl",
        bundled/"pip-1.0-py3-none-any.whl",
        root/"prefix/libexec/wheel-1.0-py3-none-any.whl",
      ]
    end

    before do
      allow(python).to receive(:prefix).and_return(root/"prefix")
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_macos?).and_return(false)
      wheels.each do |path|
        path.dirname.mkpath
        path.write "wheel"
      end
      site_packages_cellar.mkpath
      (site_packages_cellar/"old.pth").write "old"
      (site_packages/"bin").mkpath
      (site_packages/"bin/pip3.9").write "pip"
      (site_packages/"bin/wheel").write "wheel"
      (root/"prefix/bin").mkpath
      (root/"prefix/lib/python3.9/distutils").mkpath
      (root/"homebrew/bin").mkpath
      runner = Homebrew::InstallSteps::Runner.new(context: python)
      allow(runner).to receive(:run_command) do |*args|
        commands << args
        framework_compat = site_packages/"setuptools/_distutils/command/_framework_compat.py"
        framework_compat.dirname.mkpath
        framework_compat.write "    homebrew_prefix = None\n"
      end

      runner.run(Homebrew::InstallSteps::DSL.build { bootstrap_cpython })
    end

    it "replaces the old site-packages directory with a symlink", :aggregate_failures do
      expect(site_packages_cellar).to be_a_symlink
      expect(site_packages_cellar.realpath).to eq(site_packages.realpath)
      expect(site_packages_cellar/"old.pth").not_to exist
    end

    it "installs the bundled wheels and configures distutils and setuptools", :aggregate_failures do
      expect(python).to be_loaded_from_api
      expect(commands).to contain_exactly(
        start_with(root/"prefix/bin/python3.9", "-I", wheels.fetch(1)/"pip", "install")
          .and(include("--target=#{site_packages}", *wheels)),
      )
      expect((root/"prefix/lib/python3.9/distutils/distutils.cfg").read).to eq <<~INI
        [install]
        prefix=#{root}/homebrew
        [build_ext]
        include_dirs=#{root}/homebrew/include:#{root}/homebrew/opt/openssl@3/include:#{root}/homebrew/opt/sqlite/include
        library_dirs=#{root}/homebrew/lib:#{root}/homebrew/opt/openssl@3/lib:#{root}/homebrew/opt/sqlite/lib
      INI
      expect((site_packages/"setuptools/_distutils/command/_framework_compat.py").read)
        .to eq("    homebrew_prefix = '#{root}/homebrew'\n")
    end
  end

  context "when bootstrapping PyPy 3.10" do
    subject(:pypy) { api_formula("pypy3.10", "7.3.20") }

    let(:scripts_folder) { root/"homebrew/share/pypy3.10" }
    let(:installed_packages) { [] }

    before do
      require "rubygems/package"
      require "zlib"

      allow(pypy).to receive_messages(
        prefix:   root/"prefix",
        libexec:  root/"prefix/libexec",
        pkgshare: root/"prefix/share/pypy3",
      )
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      post_install_resources = root/"prefix/libexec/post-install-resources"
      post_install_resources.mkpath
      %w[setuptools pip].each do |package|
        archive = post_install_resources/"#{package}.tar.gz"
        Zlib::GzipWriter.open(archive.to_s) do |gzip|
          Gem::Package::TarWriter.new(gzip) do |tar|
            tar.mkdir "#{package}-1.0", 0755
            tar.add_file_simple "#{package}-1.0/setup.py", 0644, package.bytesize do |file|
              file.write package
            end
          end
        end
      end
      scripts_folder.mkpath
      (scripts_folder/"pip3.10").write "pip"
      (root/"prefix/libexec/lib/pypy3.10/distutils").mkpath
      command = class_double(SystemCommand, run: nil)
      runner = Homebrew::InstallSteps::Runner.new(context: pypy, command:)
      allow(runner).to receive(:run_command) do |_, *args|
        installed_packages << (Pathname.pwd/"setup.py").read if args.include?("setup.py")
      end

      runner.run(Homebrew::InstallSteps::DSL.build { bootstrap_pypy abi_version: "3.10" })
    end

    it "links site-packages into libexec", :aggregate_failures do
      site_packages = root/"homebrew/lib/pypy3.10/site-packages"
      libexec_site_packages = root/"prefix/libexec/lib/pypy3.10/site-packages"
      expect(site_packages/".keepme").to exist
      expect(libexec_site_packages).to be_a_symlink
      expect(libexec_site_packages.realpath).to eq(site_packages.realpath)
    end

    it "installs setuptools and pip and configures the script directory", :aggregate_failures do
      expect(pypy).to be_loaded_from_api
      expect(installed_packages).to contain_exactly("setuptools", "pip")
      expect((root/"prefix/libexec/lib/pypy3.10/distutils/distutils.cfg").read).to eq <<~INI
        [install]
        install-scripts=#{scripts_folder}
      INI
    end

    it "links pip into both bin directories" do
      expect([root/"prefix/bin/pip_pypy3.10", root/"homebrew/bin/pip_pypy3.10"]).to all(be_a_symlink)
    end
  end

  context "with CPython venv activation script templates" do
    let!(:script) { root/"lib/venv/scripts/common/activate" }

    let!(:directory) { root/"lib/venv/scripts/directory" }

    before do
      script.dirname.mkpath
      directory.mkpath
      script.write "activate"
      FileUtils.chmod 0444, script
      FileUtils.chmod 0555, directory

      Homebrew::InstallSteps::Runner.new(context:).make_cpython_venv_activation_scripts_writable(root/"lib")
    end

    specify "makes the templates writable", :aggregate_failures do
      expect(script.stat.mode & 0200).to eq(0200)
      expect(directory.stat.mode & 0200).to be_zero
    end
  end

  describe "runs update_gtk_icon_cache rebuild action" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build do
        update_gtk_icon_cache
      end
    end

    it "with gtk4" do
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      create_executable HOMEBREW_PREFIX/"opt/gtk4/bin/gtk4-update-icon-cache"
      allow(Utils::Path).to receive(:formula_any_version_installed?).with("gtk4").and_return(true)
      runner = Homebrew::InstallSteps::Runner.new(context:)
      expect(runner).to receive(:run_command)
        .with(root/"homebrew/opt/gtk4/bin/gtk4-update-icon-cache", "-q", "-t", "-f",
              HOMEBREW_PREFIX/"share/icons/hicolor").ordered
      runner.run(steps)
    end

    it "with gtk+3" do
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      create_executable HOMEBREW_PREFIX/"opt/gtk+3/bin/gtk3-update-icon-cache"
      allow(Utils::Path).to receive(:formula_any_version_installed?).with("gtk4").and_return(false)
      runner = Homebrew::InstallSteps::Runner.new(context:)
      expect(runner).to receive(:run_command)
        .with(root/"homebrew/opt/gtk+3/bin/gtk3-update-icon-cache", "-q", "-t", "-f",
              HOMEBREW_PREFIX/"share/icons/hicolor").ordered
      runner.run(steps)
    end
  end

  context "with a matching keychain certificate" do
    let(:run_command_output_call) do
      receive(:run_command_output)
        .with("/usr/bin/security", "find-certificate", "-a", "-c", "Charles", "-Z", sudo: true)
        .and_return(<<~EOS)
          SHA-256 hash: ABC123
          SHA-256 hash: DEF456
        EOS
    end

    let(:run_command_call) do
      receive(:run_command)
        .with("/usr/bin/security", "delete-certificate", "-Z", "ABC123", sudo: true)
        .ordered
    end

    let!(:steps) { Homebrew::InstallSteps::DSL.build { delete_keychain_certificates "Charles" } }

    let(:runner) { Homebrew::InstallSteps::Runner.new(context:) }

    specify "deletes certificates by SHA-256 hash", :aggregate_failures do
      expect(runner).to run_command_output_call
      expect(runner).to run_command_call
      expect(runner)
        .to receive(:run_command).with("/usr/bin/security", "delete-certificate", "-Z", "DEF456", sudo: true).ordered

      runner.run(steps)
    end
  end

  context "with two keychain certificates with the same name" do
    let(:certificate) { root/"home/Library/Application Support/betwixt/ssl/certs/ca.pem" }

    let(:steps) do
      path = certificate
      Homebrew::InstallSteps::DSL.build do
        delete_keychain_certificates "NodeMITMProxyCA", fingerprint_of: path
      end
    end

    let(:runner) { Homebrew::InstallSteps::Runner.new(context:) }

    before do
      write_test_file(certificate, "certificate")
      allow(runner).to receive(:run_command_output)
        .with("/usr/bin/openssl", "x509", "-fingerprint", "-sha256", "-noout", "-in", certificate)
        .and_return("sha256 Fingerprint=AB:CD:EF\n")
      allow(runner).to receive(:run_command_output)
        .with("/usr/bin/security", "find-certificate", "-a", "-c", "NodeMITMProxyCA", "-Z", sudo: true)
        .and_return(<<~EOS)
          SHA-256 hash: ABCDEF
          SHA-256 hash: FEDCBA
        EOS
    end

    it "checks the local certificate fingerprint" do
      allow(runner).to receive(:run_command)
      expect(runner).to receive(:run_command_output)
        .with("/usr/bin/openssl", "x509", "-fingerprint", "-sha256", "-noout", "-in", certificate)
        .and_return("sha256 Fingerprint=AB:CD:EF\n")
      runner.run(steps)
    end

    it "lists keychain fingerprints for the name" do
      allow(runner).to receive(:run_command)
      expect(runner).to receive(:run_command_output)
        .with("/usr/bin/security", "find-certificate", "-a", "-c", "NodeMITMProxyCA", "-Z", sudo: true)
        .and_return(<<~EOS)
          SHA-256 hash: ABCDEF
          SHA-256 hash: FEDCBA
        EOS
      runner.run(steps)
    end

    specify "only deletes the keychain certificate matching a local certificate", :aggregate_failures do
      expect(runner).to receive(:run_command)
        .with("/usr/bin/security", "delete-certificate", "-Z", "ABCDEF", sudo: true)
      runner.run(steps)
    end
  end

  context "when a local certificate is missing" do
    let!(:steps) do
      certificate = root/"missing.pem"
      path = certificate
      Homebrew::InstallSteps::DSL.build do
        delete_keychain_certificates "NodeMITMProxyCA", fingerprint_of: path
      end
    end

    specify "skips keychain certificate deletion", :aggregate_failures do
      runner = Homebrew::InstallSteps::Runner.new(context:)
      expect(runner).not_to receive(:run_command_output)
      expect(runner).not_to receive(:run_command)

      runner.run(steps)
    end
  end

  context "with staged files requiring ownership changes" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :staged_path) do
        set_permissions ["Prepared.app", "Missing.app"], "0755"
        set_permissions "Prepared.file", "0644", recursive: false
        set_ownership "Owned.app", user: "root", group: "wheel"
        set_ownership "Owned.file", user: "root", group: "wheel", recursive: false
      end
    end

    let!(:command) { class_double(SystemCommand) }

    before do
      (root/"stage/Prepared.app").mkpath
      (root/"stage/Prepared.file").write ""
      (root/"stage/Owned.app").mkpath
      (root/"stage/Owned.file").write ""

      %w[Owned.app Owned.file].each do |name|
        allow(Cask::Quarantine)
          .to receive(:app_management_permissions_granted?).with(app: root/"stage"/name, command:).and_return(true)
      end
    end

    specify "sets permissions and ownership for existing cask step paths", :aggregate_failures do
      [
        ["chmod", ["-R", "--", "0755", root/"stage/Prepared.app"], false],
        ["chmod", ["--", "0644", root/"stage/Prepared.file"], false],
        ["chown", ["-R", "--", "root:wheel", root/"stage/Owned.app"], nil],
        ["chown", ["--", "root:wheel", root/"stage/Owned.file"], nil],
      ].each { |executable, args, sudo| expect(command).to receive(:run!).with(executable, args:, sudo:).ordered }

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
    end
  end

  context "when sudo is disabled" do
    let(:steps) { Homebrew::InstallSteps::DSL.build(default_base: :staged_path) { set_ownership "Owned.file" } }

    before do
      ENV["HOMEBREW_NO_SUDO"] = "1"
      steps
      (root/"stage").mkpath
      (root/"stage/Owned.file").write ""
    end

    specify "changes ownership without sudo" do
      command = class_double(SystemCommand)

      expect(command).to receive(:run!)
        .with("chown", args: ["-R", "--", "#{User.current}:staff", root/"stage/Owned.file"], sudo: nil)

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
    end
  end

  context "with missing App Management permissions" do
    let!(:steps) { Homebrew::InstallSteps::DSL.build(default_base: :staged_path) { set_ownership "Owned.app" } }

    let!(:command) { class_double(SystemCommand) }

    before do
      (root/"stage/Owned.app").mkpath

      allow(Cask::Quarantine)
        .to receive(:app_management_permissions_granted?).with(app:     root/"stage/Owned.app",
                                                               command:).and_return(false)
    end

    specify "raises for ownership steps", :aggregate_failures do
      expect(command).not_to receive(:run!)

      expect { Homebrew::InstallSteps::Runner.new(context:, command:).run(steps) }
        .to raise_error(Cask::CaskError, /App Management permissions/)
    end
  end

  specify "does not add the default base to home paths" do
    steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
      mkdir_p "~/example"
    end

    expect(steps).to contain_exactly(
      "type" => "mkdir_p",
      "path" => {
        "path" => "~/example",
      },
    )
  end

  context "with a source directory" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :staged_path,
                                                default_target_base: :staged_path) do
        move_contents ".", "Nested"
      end
      (root/"stage").mkpath
      (root/"stage/source-file").write "source"

      Homebrew::InstallSteps::Runner.new(context:).run(steps)
    end

    specify "moves its contents" do
      expect(root/"stage/Nested/source-file").to exist
    end
  end

  context "with conditional symlinks in the staging directory" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_target_base: :staged_path) do
        symlink "target", "writable/linked-target", source_base: :relative, sudo: :if_needed
        symlink "target", "protected/linked-target", source_base: :relative, sudo: :if_needed
      end
    end

    let(:protected_dir) { root/"stage/protected" }

    let(:command) { class_double(SystemCommand) }

    before do
      (root/"stage/writable").mkpath
      protected_dir.mkpath
      FileUtils.chmod "-w", protected_dir
    end

    after { FileUtils.chmod "+w", protected_dir }

    specify "uses sudo only when an if-needed symlink target is not writable", :aggregate_failures do
      expect(command).to receive(:run!)
        .with("/bin/ln", args: ["-s", "target", protected_dir/"linked-target"], sudo: true)
      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)
      expect(root/"stage/writable/linked-target").to be_a_symlink
    end
  end

  context "for uninstall" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_target_base: :staged_path) do
        symlink "target", "linked-target", source_base: :relative, overwrite: true, remove_on_uninstall: true
      end

      (root/"stage").mkpath
      File.symlink "target", root/"stage/linked-target"

      Homebrew::InstallSteps::Runner.new(context:).run(steps, phase: :uninstall)
    end

    specify "removes symlinks marked" do
      expect(root/"stage/linked-target").not_to be_a_symlink
    end
  end

  context "with unexpected targets on uninstall" do
    before do
      steps = Homebrew::InstallSteps::DSL.build(default_target_base: :staged_path) do
        symlink "target", "linked-target", source_base: :relative, remove_on_uninstall: true
      end
      (root/"stage").mkpath
      File.symlink "different-target", root/"stage/linked-target"

      Homebrew::InstallSteps::Runner.new(context:).run(steps, phase: :uninstall)
    end

    specify "preserves symlinks" do
      expect(root/"stage/linked-target").to be_a_symlink
    end
  end

  context "with a protected symlink target" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_target_base: :staged_path) do
        symlink "target", "protected/linked-target", source_base: :relative, remove_on_uninstall: true,
                sudo: :if_needed
      end
    end

    let(:protected_dir) { root/"stage/protected" }

    let(:target) { protected_dir/"linked-target" }

    let(:command) { class_double(SystemCommand) }

    before do
      protected_dir.mkpath
      File.symlink "target", target
      FileUtils.chmod "-w", protected_dir
    end

    after { FileUtils.chmod "+w", protected_dir }

    specify "uses elevated removal for matching symlinks when needed" do
      expect(Cask::Utils).to receive(:gain_permissions_remove).with(target, command:)
      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)
    end
  end

  context "when reading a symlink requires elevation" do
    let(:target) { root/"stage/linked-target" }
    let(:command) { class_double(SystemCommand) }
    let(:sudo) { :if_needed }
    let(:steps) do
      elevation = sudo
      Homebrew::InstallSteps::DSL.build(default_target_base: :staged_path) do
        symlink "target", "linked-target", source_base: :relative,
                                          remove_on_uninstall: true, sudo: elevation
      end
    end

    before do
      target.dirname.mkpath
      File.symlink "target", target
      allow(File).to receive(:readlink).and_call_original
      allow(File).to receive(:readlink).with(target.to_s).and_raise(Errno::EACCES)
      allow(command).to receive(:run!).with("/usr/bin/readlink", args: anything,
                                                                 sudo: true) do |executable, args:, **|
        SystemCommand.run!(executable, args:)
      end
    end

    it "removes a matching symlink after reading its target with sudo" do
      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)

      expect(target).not_to be_a_symlink
    end

    it "preserves a symlink whose target does not match" do
      target.unlink
      File.symlink "different-target", target

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)

      expect(target).to be_a_symlink
    end

    it "preserves a symlink whose target differs by a trailing newline" do
      target.unlink
      File.symlink "target\n", target

      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)

      expect(target).to be_a_symlink
    end

    it "preserves the symlink and propagates a failed elevated inspection", :aggregate_failures do
      allow(command).to receive(:run!).with("/usr/bin/readlink", args: anything, sudo: true)
                                      .and_raise(ErrorDuringExecution.new([], status: 1))

      expect do
        Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)
      end.to raise_error(ErrorDuringExecution) { expect(target).to be_a_symlink }
    end

    it "checks the target before filtered removal" do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :staged_path) do
        remove "linked-target", sudo: :if_needed, symlink_target_contains: "target"
      end
      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)

      expect(target).not_to be_a_symlink
    end

    it "preserves a symlink whose target does not match the removal filter" do
      steps = Homebrew::InstallSteps::DSL.build(default_base: :staged_path) do
        remove "linked-target", sudo: :if_needed, symlink_target_contains: "other-target"
      end
      Homebrew::InstallSteps::Runner.new(context:, command:).run(steps)

      expect(target).to be_a_symlink
    end

    context "when sudo is required by the step" do
      let(:sudo) { true }

      it "removes a matching symlink after reading its target with sudo" do
        Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)

        expect(target).not_to be_a_symlink
      end
    end

    context "when sudo is not permitted by the step" do
      let(:sudo) { false }

      it "preserves the permission error" do
        expect do
          Homebrew::InstallSteps::Runner.new(context:, command:).run(steps, phase: :uninstall)
        end.to raise_error(Errno::EACCES)
      end
    end
  end

  context "with an install steps block" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_base: :var) do
        # `T.unsafe(self).system` would pass even if a private `Kernel#system` leaked in.
        T.bind(self, T.untyped)
        system "true"
      end
    end

    specify "does not expose the surrounding formula or cask DSL" do
      expect { steps }.to raise_error(NameError)
    end
  end

  context "with steps that move, copy and link" do
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :prefix, default_target_base: :var) do
        move_contents "moved", "moved"
        copy "copied/file", "copied/file"
        symlink "linked/file", "links/file", remove_on_uninstall: true
        symlink_tree "share/tree", "tree", target_base: :var
      end
    end

    specify "allows sandbox writes to the directories they change" do
      expect(Homebrew::InstallSteps::Runner.new(context:).sandbox_write_paths(steps)).to contain_exactly(
        root/"prefix/moved", root/"var/moved", root/"var/copied", root/"var/links", root/"var/tree"
      )
    end

    specify "allows sandbox writes only beside the symlinks removed on uninstall" do
      expect(Homebrew::InstallSteps::Runner.new(context:).sandbox_write_paths(steps, phase: :uninstall))
        .to eq([root/"var/links"])
    end
  end

  context "with a temporary directory for cask backups" do
    let(:backup_markers) { root/"temp/.homebrew-backups" }
    let(:steps) do
      Homebrew::InstallSteps::DSL.build(default_source_base: :temp, default_target_base: :temp) do
        move "Example.app", "Backup.app"
      end
    end

    before do
      temp = root/"temp"
      context.define_singleton_method(:temp) { temp }
    end

    specify "records a moved backup" do
      write_test_file(root/"temp/Example.app", "app")
      Homebrew::InstallSteps::Runner.new(context:).run(steps)

      expect(backup_markers/Digest::SHA256.hexdigest((root/"temp/Backup.app").to_s)).to exist
    end

    specify "refuses to move a backup that went missing" do
      source = root/"temp/Example.app"
      write_test_file(backup_markers/Digest::SHA256.hexdigest(source.to_s), "")

      expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
        .to raise_error(RuntimeError, "Expected cask backup is missing:\n#{source}")
    end
  end

  specify "hands steps that need `sudo` to the privileged step handler", :aggregate_failures do
    steps = Homebrew::InstallSteps::DSL.build(default_base: :prefix) do
      remove "protected", sudo: true
      touch "marker"
    end
    handled = []
    Homebrew::InstallSteps::Runner.new(context:).run(steps, privileged_step_handler: ->(index) { handled << index })

    expect(handled).to eq([0])
    expect(root/"prefix/marker").to exist
  end

  specify "builds version placeholders" do
    steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
      write_file "version", "#{version} #{version.major_minor}"
    end

    expect(steps.fetch(0).fetch("content")).to eq("{{version}} {{version.major_minor}}")
  end

  specify "expands Homebrew and user tokens" do
    ENV["USER"] = "brewtester"
    steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
      write_file "tokens", "{{HOMEBREW_BREW_FILE}} {{HOMEBREW_CELLAR}} {{user}}"
    end
    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect((root/"var/tokens").read).to eq("#{HOMEBREW_BREW_FILE} #{HOMEBREW_CELLAR} brewtester")
  end

  specify "skips steps guarded by conditions it does not know" do
    guards = [{ "condition" => "on", "value" => "plan9" }, { "condition" => "when_the_moon_is_full" }]
    steps = guards.each_with_index.map do |guard, index|
      { "type" => "touch", "path" => { "base" => "prefix", "path" => "marker-#{index}" }, "guards" => [guard] }
    end
    (root/"prefix").mkpath
    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect((root/"prefix").children).to be_empty
  end

  specify "rejects a step of an unknown type" do
    expect { Homebrew::InstallSteps::Runner.new(context:).run([{ "type" => "defragment" }]) }
      .to raise_error(ArgumentError, "unknown install step: defragment")
  end

  specify "resolves a base that only the cask configuration provides" do
    config = Struct.new(:appdir).new(root/"Applications")
    context.define_singleton_method(:config) { config }
    steps = Homebrew::InstallSteps::DSL.build(default_base: :appdir) { touch "marker" }
    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect(root/"Applications/marker").to exist
  end

  specify "links to a path in the `opt` prefix of another formula" do
    steps = Homebrew::InstallSteps::DSL.build(default_target_base: :prefix) do
      symlink "bin/tool", "tool", source_base: :formula_opt_prefix, source_formula: "foo"
    end
    Homebrew::InstallSteps::Runner.new(context:).run(steps)

    expect((root/"prefix/tool").readlink).to eq(HOMEBREW_PREFIX/"opt/foo/bin/tool")
  end

  context "with a tree to link" do
    before do
      write_test_file(root/"prefix/share/tree/nested/file", "content")
      write_test_file(root/"prefix/lib/libexample.1.dylib", "library")
    end

    specify "creates the directories of the tree and links its files", :aggregate_failures do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :prefix) do
        symlink_tree "share/tree", "tree", target_base: :var
      end
      Homebrew::InstallSteps::Runner.new(context:).run(steps)

      expect(root/"var/tree/nested").to be_a_directory
      expect(root/"var/tree/nested").not_to be_a_symlink
      expect((root/"var/tree/nested/file").realpath).to eq((root/"prefix/share/tree/nested/file").realpath)
    end

    specify "links the only match of a source glob to the target" do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :prefix, default_target_base: :var) do
        symlink "lib/libexample.*.dylib", "libexample.dylib", source_glob: true
      end
      Homebrew::InstallSteps::Runner.new(context:).run(steps)

      expect((root/"var/libexample.dylib").readlink).to eq(root/"prefix/lib/libexample.1.dylib")
    end

    specify "copies a directory recursively" do
      steps = Homebrew::InstallSteps::DSL.build(default_source_base: :prefix, default_target_base: :var) do
        copy "share/tree", "copied", recursive: true
      end
      Homebrew::InstallSteps::Runner.new(context:).run(steps)

      expect((root/"var/copied/nested/file").read).to eq("content")
    end
  end

  context "when configuring the GCC runtime against the glibc formula" do
    subject(:configure_gcc_runtime) do
      Homebrew::InstallSteps::Runner.new(context:, command:)
                                    .run(Homebrew::InstallSteps::DSL.build { configure_gcc_runtime })
    end

    let(:libgcc) { root/"gcc/lib/gcc/15" }
    let(:command) { class_double(SystemCommand) }

    before do
      context.define_singleton_method(:version) { "15.1.0" }
      libgcc.mkpath
      write_test_file(root/"glibc/lib/crti.o", "crt")
      allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_linux?).and_return(true)
      allow(Utils::Path).to receive_messages(formula_any_version_installed?: true, formula_opt_lib: root/"glibc/lib",
                                             formula_opt_include: root/"glibc/include")
      { "-print-libgcc-file-name" => "#{libgcc}/libgcc_s.so\n",
        "-dumpspecs"              => "*link:\n+ %o \n" }.each do |flag, stdout|
        allow(command).to receive(:run!).with(root/"prefix/bin/gcc-15", args: [flag], sudo: false, print_stderr: true)
                                        .and_return(instance_double(SystemCommand::Result, stdout:))
      end
    end

    it "links the startup objects of glibc" do
      configure_gcc_runtime

      expect((libgcc/"crti.o").readlink).to eq(root/"glibc/lib/crti.o")
    end

    it "searches glibc for libraries and headers" do
      configure_gcc_runtime

      expect((libgcc/"specs").read)
        .to include("-nostdlib -L#{libgcc} -L#{root}/glibc/lib", "-idirafter #{root}/glibc/include")
    end
  end

  context "when bootstrapping a framework build of CPython" do
    subject(:bootstrap_cpython) do
      Homebrew::InstallSteps::Runner.new(context:, command:)
                                    .run(Homebrew::InstallSteps::DSL.build { bootstrap_cpython })
    end

    let(:lib_cellar) { root/"prefix/Frameworks/Python.framework/Versions/3.13/lib/python3.13" }
    let(:command) { class_double(SystemCommand, run!: nil) }

    before do
      frameworks = root/"prefix/Frameworks"
      context.define_singleton_method(:frameworks) { frameworks }
      context.define_singleton_method(:version) { "3.13.1" }
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      allow(Homebrew::SimulateSystem).to receive(:simulating_or_running_on_macos?).and_return(true)
      bundled = lib_cellar/"ensurepip/_bundled"
      [bundled/"setuptools", bundled/"pip", root/"prefix/libexec/wheel"].each do |wheel|
        write_test_file(Pathname("#{wheel}-1.0-py3-none-any.whl"), "wheel")
      end
      %w[pip3.13 wheel].each do |script|
        write_test_file(root/"homebrew/lib/python3.13/site-packages/bin/#{script}", script)
      end
      (root/"prefix/bin").mkpath
    end

    it "links site-packages into the framework" do
      bootstrap_cpython

      expect((lib_cellar/"site-packages").realpath).to eq((root/"homebrew/lib/python3.13/site-packages").realpath)
    end

    it "runs `pip` from the wheel bundled in the framework" do
      pip = lib_cellar/"ensurepip/_bundled/pip-1.0-py3-none-any.whl/pip"
      expect(command).to receive(:run!)
        .with(root/"prefix/bin/python3.13", hash_including(args: array_including(pip)))

      bootstrap_cpython
    end
  end

  context "when bootstrapping PyPy 3.9 as `pypy3`" do
    subject(:bootstrap_pypy) do
      command = class_double(SystemCommand, run: nil)
      allow(command).to receive(:run!) { installed_packages << (Pathname.pwd/"setup.py").read }
      Homebrew::InstallSteps::Runner.new(context:, command:)
                                    .run(Homebrew::InstallSteps::DSL.build { bootstrap_pypy abi_version: "3.9" })
    end

    let(:scripts_folder) { root/"homebrew/share/pypy3.9" }
    let(:installed_packages) { [] }

    before do
      require "rubygems/package"
      require "zlib"

      pkgshare = root/"prefix/share/pypy3"
      context.define_singleton_method(:name) { "pypy3" }
      context.define_singleton_method(:pkgshare) { pkgshare }
      stub_const("HOMEBREW_PREFIX", root/"homebrew")
      %w[setuptools pip].each do |package|
        archive = root/"prefix/libexec/post-install-resources/#{package}.tar.gz"
        archive.dirname.mkpath
        Zlib::GzipWriter.open(archive.to_s) do |gzip|
          Gem::Package::TarWriter.new(gzip) do |tar|
            tar.add_file_simple("setup.py", 0644, package.bytesize) { |file| file.write package }
            tar.add_file_simple("README", 0644, 0)
          end
        end
      end
      write_test_file(pkgshare/"pip3.9", "pip")
      scripts_folder.dirname.mkpath
      scripts_folder.make_symlink(root/"stale-scripts")
      (root/"prefix/libexec/lib/pypy3.9/distutils").mkpath
    end

    it "replaces a scripts symlink with links to the bundled scripts", :aggregate_failures do
      bootstrap_pypy

      expect(scripts_folder).not_to be_a_symlink
      expect((scripts_folder/"pip3.9").realpath).to eq((root/"prefix/share/pypy3/pip3.9").realpath)
    end

    it "links the scripts into libexec" do
      bootstrap_pypy

      expect((root/"prefix/libexec/bin").realpath).to eq(scripts_folder.realpath)
    end

    it "installs archives without a top-level directory from where they were unpacked" do
      bootstrap_pypy

      expect(installed_packages).to contain_exactly("setuptools", "pip")
    end

    it "also links `pip` as `pip_pypy3`" do
      bootstrap_pypy

      expect([root/"prefix/bin/pip_pypy3", root/"homebrew/bin/pip_pypy3"].map(&:realpath))
        .to all(eq((root/"prefix/share/pypy3/pip3.9").realpath))
    end
  end

  context "with deprecated install steps syntax" do
    before { Homebrew.raise_deprecation_exceptions = false }

    specify "still builds the `name` placeholder", :aggregate_failures do
      expect do
        steps = Homebrew::InstallSteps::DSL.build(default_base: :var) { write_file "identity", name }
        expect(steps.fetch(0).fetch("content")).to eq("{{name}}")
      end.to output(/Calling `name` in an install steps block is deprecated. Use `formula_name` instead\./).to_stderr
    end

    specify "still builds a symlink step for `ln_s`", :aggregate_failures do
      symlink_steps = Homebrew::InstallSteps::DSL.build { symlink "source", "target", remove_on_uninstall: true }

      expect do
        steps = Homebrew::InstallSteps::DSL.build { ln_s "source", "target", uninstall: true }
        expect(steps).to eq(symlink_steps)
      end.to output(/Calling `ln_s` in an install steps block is deprecated. Use `symlink` instead\./).to_stderr
    end

    specify "still removes a symlink declared with `uninstall:` on uninstall", :aggregate_failures do
      expect do
        steps = Homebrew::InstallSteps::DSL.build { symlink "source", "target", uninstall: true }
        expect(steps.fetch(0)).to include("uninstall" => true)
      end.to output(/Calling `uninstall:` in `symlink` is deprecated. Use `remove_on_uninstall:`/).to_stderr
    end

    specify "still searches `PATH` for `base: :path`", :aggregate_failures do
      ENV["PATH"] = (root/"search").to_s
      write_test_file(root/"search/tool", "")
      steps = Homebrew::InstallSteps::DSL.build(default_base: :var) do
        if_path_exists("tool", base: :path) { touch "found" }
      end

      expect { Homebrew::InstallSteps::Runner.new(context:).run(steps) }
        .to output(/Calling `base: :path` in an install steps block is deprecated/).to_stderr
      expect(root/"var/found").to exist
    end
  end
end
