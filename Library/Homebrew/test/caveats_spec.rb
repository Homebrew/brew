# typed: true
# frozen_string_literal: true

require "utils/shell"

require "formula"
require "caveats"

RSpec.describe Caveats do
  subject(:caveats) { described_class.new(f) }

  let(:f) do
    formula(url: "foo-1.0")
  end

  specify "#f" do
    expect(caveats.formula).to eq(f)
  end

  describe "#empty?" do
    it "returns true if the Formula has no caveats" do
      expect(caveats).to be_empty
    end

    it "returns false if the Formula has caveats" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"

        def caveats
          "something"
        end
      end

      expect(described_class.new(f)).not_to be_empty
    end
  end

  describe "#caveats" do
    context "when f.keg_only is not nil" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          keg_only "some reason"
        end
      end
      let(:caveats) { described_class.new(f).caveats }

      it "tells formula is keg_only" do
        expect(caveats).to include("keg-only")
      end

      it "omits keg-only caveats when the formula is linked" do
        allow(f).to receive(:linked?).and_return(true)

        expect(caveats).to be_empty
      end

      it "gives command to be run when f.bin is a directory" do
        Pathname.new(f.bin).mkpath
        expect(caveats).to include(f.opt_bin.to_s)
      end

      it "gives command to be run when f.sbin is a directory" do
        Pathname.new(f.sbin).mkpath
        expect(caveats).to include(f.opt_sbin.to_s)
      end

      it "gives command to be run when f.lib is a directory" do
        Pathname.new(f.lib).mkpath
        expect(caveats).to include("-L#{f.opt_lib}")
      end

      it "gives command to be run when f.include is a directory" do
        Pathname.new(f.include).mkpath
        expect(caveats).to include("-I#{f.opt_include}")
      end

      it "gives PKG_CONFIG_PATH when f.lib/'pkgconfig' and f.share/'pkgconfig' are directories" do
        allow_any_instance_of(Object).to receive(:which).with(any_args).and_return(Pathname.new("blah"))

        Pathname.new(f.share/"pkgconfig").mkpath
        Pathname.new(f.lib/"pkgconfig").mkpath

        expect(caveats).to include("#{f.opt_lib}/pkgconfig", "#{f.opt_share}/pkgconfig")
      end

      it "gives CMAKE_PREFIX_PATH when f.lib/'cmake' is a directory" do
        allow_any_instance_of(Object).to receive(:which).with(any_args).and_return(Pathname.new("blah"))
        (f.lib/"cmake").mkpath

        expect(caveats).to include("If `cmake` cannot find #{f.name}, set:", "CMAKE_PREFIX_PATH", f.opt_prefix.to_s)
      end

      it "omits the reason on request" do
        expect(described_class.new(f).keg_only_text(skip_reason: true)).to eq("\n")
      end
    end

    context "with formula, keg-only and service caveats" do
      let(:f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          keg_only "some reason"

          def caveats
            "something else"
          end

          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
          end
        end
      end

      let(:caveats) { described_class.new(f).caveats }

      it "adds the correct amount of new lines to the output", :aggregate_failures do
        allow(Utils::Service).to receive_messages(running?: false, systemctl?: true)
        expect(caveats).to include("something else")
        expect(caveats).to include("keg-only")
        expect(caveats).to include("without a background service, run:")
        expect(caveats.count("\n")).to eq(9)
      end
    end

    describe "shell completions" do
      let(:f) do
        formula(url: "foo-1.0")
      end
      let(:caveats) { described_class.new(f) }
      let(:path) { Utils::Path.resolved_path(f.prefix) }

      let(:zsh_site_functions) { path/"share/zsh/site-functions" }
      let(:pwsh_completion_dir) { path/"share/pwsh/completions" }

      before do
        # don't try to load/fetch gcc/glibc
        allow(DevelopmentTools).to receive_messages(needs_libc_formula?: false, needs_compiler_formula?: false)

        allow_any_instance_of(Object).to receive(:which).with(any_args).and_return(Pathname.new("shell"))
        allow(Utils::Shell).to receive_messages(preferred: nil, parent: nil)
      end

      it "includes where Bash completions have been installed to" do
        bash_completion_dir = path/"etc/bash_completion.d"
        bash_completion_dir.mkpath
        FileUtils.touch bash_completion_dir/f.name
        expect(caveats.completions_and_elisp.join).to include(HOMEBREW_PREFIX/"etc/bash_completion.d")
      end

      it "includes where fish completions have been installed to" do
        fish_vendor_completions = path/"share/fish/vendor_completions.d"
        fish_vendor_completions.mkpath
        FileUtils.touch fish_vendor_completions/f.name
        expect(caveats.completions_and_elisp.join).to include(HOMEBREW_PREFIX/"share/fish/vendor_completions.d")
      end

      it "includes where zsh completions have been installed to" do
        zsh_site_functions.mkpath
        FileUtils.touch zsh_site_functions/f.name
        expect(caveats.completions_and_elisp.join).to include(HOMEBREW_PREFIX/"share/zsh/site-functions")
      end

      it "includes where pwsh completions have been installed to" do
        pwsh_completion_dir.mkpath
        FileUtils.touch pwsh_completion_dir/f.name
        expect(caveats.completions_and_elisp.join).to include(HOMEBREW_PREFIX/"share/pwsh/completions")
      end

      it "includes where Emacs Lisp files have been installed to" do
        elisp_dir = path/"share/emacs/site-lisp"/f.name
        elisp_dir.mkpath
        FileUtils.touch elisp_dir/"#{f.name}.el"

        expect(caveats.completions_and_elisp).to include(<<~EOS)
          Emacs Lisp files have been installed to:
            #{HOMEBREW_PREFIX}/share/emacs/site-lisp/#{f.name}
        EOS
      end
    end
  end

  describe "#caveats when service block is defined" do
    before do
      allow(Utils::Service).to receive_messages(launchctl?: true, systemctl?: true)
    end

    context "with a service" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"php", "test"]
          end
        end
      end

      it "gives service information", :aggregate_failures do
        caveats = described_class.new(test_f).caveats

        expect(test_f.service?).to be(true)
        expect(caveats).to include("#{test_f.bin}/php test")
        expect(caveats).to include("To start #{test_f.full_name} without a background service, run:")
      end

      it "warns that `brew services` does not work under tmux without a clipboard" do
        ENV["HOMEBREW_TMUX"] = "1"
        allow(Utils::Service).to receive(:running?).and_return(false)
        allow(File).to receive(:executable?).and_call_original
        allow(File).to receive(:executable?).with("/usr/bin/pbpaste").and_return(true)
        allow(SystemCommand).to receive(:quiet_system).with("/usr/bin/pbpaste").and_return(false)

        expect(described_class.new(test_f).caveats)
          .to end_with("\nWarning: `brew services` does not work under `tmux`. Run it outside this session.\n")
      end
    end

    context "when no service daemon is found" do
      let!(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
          end
        end
      end

      it "prints warning", :aggregate_failures do
        expect(Utils::Service).to receive(:launchctl?).and_return(false)
        expect(Utils::Service).to receive(:systemctl?).and_return(false)
        expect(described_class.new(test_f).caveats).to include("Homebrew could not find `launchctl` or `systemctl`.")
      end
    end

    context "when service.require_root is true" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
            require_root true
          end
        end
      end

      it "prints service startup information", :aggregate_failures do
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(false)
        expect(described_class.new(test_f).caveats).to include("startup")
      end
    end

    context "with login information" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
          end
        end
      end

      it "prints the service login information", :aggregate_failures do
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(false)
        expect(described_class.new(test_f).caveats).to include("restart at login")
      end
    end

    context "with a running root service" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
            require_root true
          end
        end
      end

      it "explains how to restart it after upgrade", :aggregate_failures do
        f_obj = described_class.new(test_f)
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(true)
        expect(f_obj.caveats).to include("  sudo brew services restart #{test_f.full_name}")
      end
    end

    context "with a running user service" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
          end
        end
      end

      it "explains how to restart it after upgrade", :aggregate_failures do
        f_obj = described_class.new(test_f)
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(true)
        expect(f_obj.caveats).to include("  brew services restart #{test_f.full_name}")
      end
    end

    context "with a stopped root service" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
            require_root true
          end
        end
      end

      it "explains how to start it after upgrade", :aggregate_failures do
        f_obj = described_class.new(test_f)
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(false)
        expect(f_obj.caveats).to include("  sudo brew services start #{test_f.full_name}")
      end
    end

    context "with a stopped user service" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd"]
          end
        end
      end

      it "explains how to start it after upgrade", :aggregate_failures do
        f_obj = described_class.new(test_f)
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(false)
        expect(f_obj.caveats).to include("  brew services start #{test_f.full_name}")
      end
    end

    context "with a manual service command" do
      let!(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            run [bin/"cmd", "start"]
            environment_variables VAR: "foo"
          end
        end
      end

      it "includes the command" do
        cmd = "#{HOMEBREW_CELLAR}/formula_name/1.0/bin/cmd"
        caveats = described_class.new(test_f).caveats

        expect(caveats).to include("without a background service, run:", "VAR=\"foo\" #{cmd} start")
      end
    end

    context "when there are custom service files" do
      let(:test_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          service do
            T.bind(self, Homebrew::Service)
            name macos: "custom.mxcl.foo", linux: "custom.foo"
          end
        end
      end

      it "prints info", :aggregate_failures do
        expect(Utils::Service).to receive(:installed?).with(test_f).once.and_return(true)
        expect(Utils::Service).to receive(:running?).with(test_f).once.and_return(false)
        expect(described_class.new(test_f).caveats).to include("restart at login")
      end
    end
  end

  describe "#caveats PATH shadowing" do
    sig { returns(Formula) }
    let(:f) do
      formula(url: "foo-1.0")
    end

    before do
      Pathname.new(f.opt_bin).mkpath
      FileUtils.touch(f.opt_bin/"foo")
      FileUtils.chmod(0755, f.opt_bin/"foo")
      allow(f).to receive(:any_version_installed?).and_return(true)
      allow_any_instance_of(Object).to receive(:which).and_call_original
    end

    context "with executables shadowed on PATH" do
      before do
        %w[bar baz].each do |name|
          FileUtils.touch(f.opt_bin/name)
          FileUtils.chmod(0755, f.opt_bin/name)
        end

        { "foo" => "/usr/local/bin", "bar" => "/usr/local/bin", "baz" => "/opt/local/bin" }.each do |name, dir|
          shadower = Pathname.new("#{dir}/#{name}")
          allow_any_instance_of(Object).to receive(:which).with(name, ORIGINAL_PATHS).and_return(shadower)
          allow(shadower).to receive(:realpath).and_return(shadower)
        end
        allow(f.opt_bin).to receive(:children).and_return([f.opt_bin/"foo", f.opt_bin/"baz", f.opt_bin/"bar"])
      end

      it "groups them by directory in alphabetical order" do
        expect(described_class.new(f).shadowed_path_text)
          .to include("commands from /usr/local/bin instead of #{f.name}'s:\nbar\nfoo\n" \
                      "Your shell uses these commands from /opt/local/bin instead of #{f.name}'s:\nbaz\n")
      end
    end

    context "with a terminal" do
      before do
        FileUtils.touch(f.opt_bin/"bar")
        FileUtils.chmod(0755, f.opt_bin/"bar")
        %w[foo bar].each do |name|
          shadower = Pathname.new("/usr/local/bin/#{name}")
          allow_any_instance_of(Object).to receive(:which).with(name, ORIGINAL_PATHS).and_return(shadower)
          allow(shadower).to receive(:realpath).and_return(shadower)
        end
      end

      it "lays out shadowed executables in compact columns" do
        allow($stdout).to receive(:tty?).and_return(true)
        allow(Tty).to receive(:width).and_return(80)

        expect(described_class.new(f).shadowed_path_text)
          .to include("commands from /usr/local/bin instead of #{f.name}'s:\nbar  foo\n")
      end
    end

    it "does not warn when PATH resolves to the formula's own executable" do
      own = f.opt_bin/"foo"
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(own)

      expect(described_class.new(f).shadowed_path_text).to be_nil
    end

    it "has no pinned sibling text when PATH resolves to an unrelated command" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(shadower).to receive(:realpath).and_return(shadower)

      expect(described_class.new(f).pinned_sibling_text).to be_nil
    end

    it "ignores an executable on PATH that no longer exists" do
      missing = HOMEBREW_PREFIX/"bin/missing-foo"
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(missing)

      expect(described_class.new(f).shadowed_path_text).to be_nil
    end

    it "treats an executable that disappears during the check as an unrelated command" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(shadower).to receive(:realpath).and_invoke(-> { shadower }, -> { raise Errno::ENOENT })

      expect(described_class.new(f).shadowed_path_text)
        .to include("commands from /usr/local/bin instead of #{f.name}'s:\nfoo\n")
    end

    context "with a keg-only formula" do
      let(:keg_only_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          keg_only "some reason"
        end
      end

      before do
        Pathname.new(keg_only_f.opt_bin).mkpath
        FileUtils.touch(keg_only_f.opt_bin/"foo")
        FileUtils.chmod(0755, keg_only_f.opt_bin/"foo")
      end

      it "does not warn" do
        allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS)
                                                        .and_return(Pathname.new("/usr/local/bin/foo"))

        expect(described_class.new(keg_only_f).shadowed_path_text).to be_nil
      end
    end

    context "when the queried formula itself is not installed" do
      let(:uninstalled_f) do
        formula("foo@old", url: "foo-1.0") do
          T.bind(self, T.class_of(Formula))
          keg_only :versioned_formula
        end
      end

      before do
        write_test_file(uninstalled_f.opt_bin/"foo", "").chmod(0755)

        sibling_shadower = write_test_file(HOMEBREW_CELLAR/"foo@2.0/2.0/bin/foo", "#!/bin/sh\n")
        sibling_shadower.chmod(0755)

        allow(uninstalled_f).to receive_messages(versioned_formulae_names: ["foo@2.0"],
                                                 unversioned_formula_name: "foo",
                                                 any_version_installed?:   false)
        allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(sibling_shadower)
      end

      it "does not warn" do
        expect(described_class.new(uninstalled_f).shadowed_path_text).to be_nil
      end
    end

    context "when a sibling keg is linked over it" do
      let(:keg_only_f) do
        formula("foo@1.0", url: "foo-1.0") do
          T.bind(self, T.class_of(Formula))
          keg_only :versioned_formula
        end
      end

      let(:sibling_shadower) do
        linked_command = HOMEBREW_PREFIX/"bin/foo"
        linked_command.make_relative_symlink(write_test_file(HOMEBREW_CELLAR/"foo@2.0/2.0/bin/foo", "#!/bin/sh\n"))
        linked_command
      end

      before do
        write_test_file(keg_only_f.opt_bin/"foo", "").chmod(0755)

        sibling_shadower.chmod(0755)

        allow(keg_only_f).to receive_messages(versioned_formulae_names: ["foo@2.0"],
                                              unversioned_formula_name: "foo",
                                              any_version_installed?:   true)
        allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(sibling_shadower)
        HOMEBREW_LINKED_KEGS.mkpath
        (HOMEBREW_LINKED_KEGS/"foo@2.0").make_relative_symlink(HOMEBREW_CELLAR/"foo@2.0/2.0")
      end

      it "warns for a keg-only formula" do
        text = described_class.new(keg_only_f).shadowed_path_text
        expect(text).to include(
          "linked foo@2.0 commands from #{sibling_shadower.dirname} instead of foo@1.0's:\nfoo\n",
          "Run `brew link foo@1.0`",
        )
      end

      it "suggests removing the pin first for a pinned keg-only formula" do
        expect(described_class.new(keg_only_f).pinned_sibling_text).to eq(<<~EOS)
          foo@1.0 is pinned, but foo@2.0 (2.0) is the linked version.
          To remove the pin, run:
            brew unpin foo@1.0
          Or to switch to foo@1.0, run:
            brew link foo@1.0
        EOS
      end

      it "suggests linking first for a pinned formula that is not keg-only" do
        allow(keg_only_f).to receive(:keg_only?).and_return(false)

        expect(described_class.new(keg_only_f).pinned_sibling_text).to eq(<<~EOS)
          foo@1.0 is pinned, but foo@2.0 (2.0) is the linked version.
          To switch to foo@1.0, run:
            brew link foo@1.0
          Or to remove the pin, run:
            brew unpin foo@1.0
        EOS
      end

      it "suggests only removing the pin when `brew link` would need `--force`" do
        allow(keg_only_f).to receive(:keg_only_reason).and_return(KegOnlyReason.new("it conflicts with bar", ""))

        expect(described_class.new(keg_only_f).pinned_sibling_text).to eq(<<~EOS)
          foo@1.0 is pinned, but foo@2.0 (2.0) is the linked version.
          To remove the pin, run:
            brew unpin foo@1.0
        EOS
      end

      it "suggests only removing the pin when a command is found through the sibling's `opt` directory" do
        write_test_file(keg_only_f.opt_bin/"zoo", "").chmod(0755)
        (HOMEBREW_PREFIX/"opt/foo@2.0").make_relative_symlink(HOMEBREW_CELLAR/"foo@2.0/2.0")
        opt_command = write_test_file(HOMEBREW_PREFIX/"opt/foo@2.0/bin/zoo", "")
        allow_any_instance_of(Object).to receive(:which).with("zoo", ORIGINAL_PATHS).and_return(opt_command)

        expect(described_class.new(keg_only_f).pinned_sibling_text).to eq(<<~EOS)
          foo@1.0 is pinned, but foo@2.0 (2.0) is the linked version.
          To remove the pin, run:
            brew unpin foo@1.0
        EOS
      end

      it "has no pinned sibling text when the sibling is not linked" do
        (HOMEBREW_LINKED_KEGS/"foo@2.0").unlink

        expect(described_class.new(keg_only_f).pinned_sibling_text).to be_nil
      end

      it "skips an unlinked sibling that shadows an earlier executable" do
        write_test_file(keg_only_f.opt_bin/"bar", "").chmod(0755)
        unlinked_shadower = write_test_file(HOMEBREW_CELLAR/"foo@3.0/3.0/bin/bar", "")
        allow(keg_only_f).to receive(:versioned_formulae_names).and_return(["foo@2.0", "foo@3.0"])
        allow_any_instance_of(Object).to receive(:which).with("bar", ORIGINAL_PATHS).and_return(unlinked_shadower)

        expect(described_class.new(keg_only_f).pinned_sibling_text).to include("but foo@2.0 (2.0) is the linked")
      end
    end

    context "with a linked keg-only formula" do
      let(:keg_only_f) do
        formula do
          T.bind(self, T.class_of(Formula))
          url "foo-1.0"
          keg_only "some reason"
        end
      end

      before do
        Pathname.new(keg_only_f.opt_bin).mkpath
        FileUtils.touch(keg_only_f.opt_bin/"foo")
        FileUtils.chmod(0755, keg_only_f.opt_bin/"foo")
        allow(keg_only_f).to receive_messages(linked?: true, any_version_installed?: true)
      end

      it "warns about the link" do
        shadower = Pathname.new("/usr/local/bin/foo")
        allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
        allow(shadower).to receive(:realpath).and_return(shadower)

        expect(described_class.new(keg_only_f).shadowed_path_text)
          .to include("commands from #{shadower.dirname} instead of #{f.name}'s:\nfoo\n")
      end
    end

    it "does not warn when HOMEBREW_NO_PATH_SHADOW_CHECK is set" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(Homebrew::EnvConfig).to receive(:no_path_shadow_check?).and_return(true)

      expect(described_class.new(f).shadowed_path_text).to be_nil
    end

    context "with multiple executables" do
      let(:shadower) { Pathname.new("/usr/local/bin/foo") }

      it "looks up each executable on PATH only once" do
        allow(shadower).to receive(:realpath).and_return(shadower)
        caveats = described_class.new(f)
        expect(caveats).to receive(:which).with("foo", ORIGINAL_PATHS).once.and_return(shadower)

        caveats.shadowed_path_executables
        caveats.shadowed_path_text
      end
    end

    it "is included in the caveats by default" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(shadower).to receive(:realpath).and_return(shadower)

      expect(described_class.new(f).caveats)
        .to include("Your shell uses these commands from /usr/local/bin instead of #{f.name}'s:\nfoo\n")
    end

    it "is not included in the caveats when `shadowed_path` is false" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(shadower).to receive(:realpath).and_return(shadower)

      expect(described_class.new(f, shadowed_path: false).caveats).not_to include("shadowed")
    end

    it "shows the opt-out hint by default" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(shadower).to receive(:realpath).and_return(shadower)

      expect(described_class.new(f).shadowed_path_text).to include("HOMEBREW_NO_PATH_SHADOW_CHECK=1")
    end

    it "hides the opt-out hint when HOMEBREW_NO_ENV_HINTS is set" do
      shadower = Pathname.new("/usr/local/bin/foo")
      allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(shadower)
      allow(shadower).to receive(:realpath).and_return(shadower)
      allow(Homebrew::EnvConfig).to receive(:no_env_hints?).and_return(true)

      expect(described_class.new(f).shadowed_path_text).not_to include("HOMEBREW_NO_PATH_SHADOW_CHECK")
    end

    context "with the keg name and adds a `brew link` hint" do
      let(:sibling_keg_bin) { HOMEBREW_CELLAR/"#{f.name}@1.0/1.0/bin" }

      let(:sibling_shadower) { sibling_keg_bin/"foo" }

      before do
        sibling_keg_bin.mkpath

        sibling_shadower.write("#!/bin/sh\n")
        sibling_shadower.chmod(0755)

        allow(f).to receive_messages(versioned_formulae_names: ["#{f.name}@1.0"], unversioned_formula_name: nil)
        allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(sibling_shadower)
      end

      it "annotates sibling-keg shadowers" do
        text = described_class.new(f).shadowed_path_text
        expect(text)
          .to include("linked #{f.name}@1.0 commands from #{sibling_shadower.dirname} instead of #{f.name}'s:\nfoo\n")
          .and include("Run `brew link #{f.name}`").and exclude("Your shell uses these commands")
      end
    end

    context "when shadowers are mixed" do
      let(:sibling_shadower) do
        write_test_file(HOMEBREW_CELLAR/"#{f.name}@1.0/1.0/bin/foo", "#!/bin/sh\n")
      end

      let(:bar_shadower) { Pathname.new("/usr/local/bin/bar") }

      let(:text) { described_class.new(f).shadowed_path_text }

      before do
        write_test_file(f.opt_bin/"bar", "").chmod(0755)

        sibling_shadower.chmod(0755)

        allow(bar_shadower).to receive(:realpath).and_return(bar_shadower)

        allow(f).to receive_messages(versioned_formulae_names: ["#{f.name}@1.0"], unversioned_formula_name: nil)
        allow_any_instance_of(Object).to receive(:which).with("foo", ORIGINAL_PATHS).and_return(sibling_shadower)
        allow_any_instance_of(Object).to receive(:which).with("bar", ORIGINAL_PATHS).and_return(bar_shadower)
      end

      it "annotates only the sibling line" do
        expect(text).to include(
          "linked #{f.name}@1.0 commands from #{sibling_shadower.dirname} instead of #{f.name}'s:\nfoo\n",
          "Your shell uses these commands from #{bar_shadower.dirname} instead of #{f.name}'s:\nbar\n",
          "Run `brew link #{f.name}`",
        )
      end
    end
  end
end
