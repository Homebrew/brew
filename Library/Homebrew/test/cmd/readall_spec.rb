# typed: strict
# frozen_string_literal: true

require "cmd/readall"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::ReadallCmd do
  sig { returns(Pathname) }
  let(:tap_path) { CoreCaskTap.instance.path }

  it_behaves_like "parseable arguments"

  context "for a given Tap" do
    before do
      formula_file = setup_test_formula "testball"

      alias_file = CoreTap.instance.alias_dir/"foobar"
      alias_file.parent.mkpath

      FileUtils.ln_s formula_file, alias_file
    end

    it "imports all Formulae", :integration_test do
      expect { brew "readall", "--aliases", "--syntax", CoreTap.instance.name }
        .to be_a_success.and not_to_output.to_stdout.and not_to_output.to_stderr
    end
  end

  context "with a tap containing untrusted files" do
    sig { returns(Tap) }
    let(:tap) do
      trusted_formula = Pathname("trusted-formula.rb")
      untrusted_formula = Pathname("untrusted-formula.rb")
      trusted_cask = Pathname("trusted-cask.rb")
      untrusted_cask = Pathname("untrusted-cask.rb")
      instance_double(
        Tap,
        formula_files: [trusted_formula, untrusted_formula],
        cask_files:    [trusted_cask, untrusted_cask],
      )
    end

    before do
      allow(Tap).to receive(:installed).and_return([tap])
      allow(Homebrew::Trust).to receive_messages(
        trusted_formula_files: [Pathname("trusted-formula.rb")],
        trusted_cask_files:    [Pathname("trusted-cask.rb")],
      )
    end

    it "validates only the trusted items" do
      options = {
        aliases: false, no_simulate: false, os_arch_combinations: OnSystem::ALL_OS_ARCH_COMBINATIONS,
        formula_files: [Pathname("trusted-formula.rb")],
        cask_files: [Pathname("trusted-cask.rb")]
      }
      expect(Readall).to receive(:valid_tap?).with(tap, **options).and_return(true)
      described_class.new([]).run
    end
  end

  it "validates only the platforms given by `--os` and `--arch`" do
    tap = instance_double(Tap, formula_files: [], cask_files: [])
    allow(Tap).to receive(:installed).and_return([tap])
    expect(Readall).to receive(:valid_tap?).with(tap, hash_including(os_arch_combinations: [[:linux, :arm]]))
                                           .and_return(true)

    described_class.new(["--os=linux", "--arch=arm"]).run
  end

  it "checks the syntax of Homebrew's own Ruby files with `--syntax`", :aggregate_failures do
    allow(Tap).to receive(:installed).and_return([])
    expect(Readall).to receive(:valid_ruby_syntax?) do |files|
      expect(files).to include(HOMEBREW_LIBRARY_PATH/"cmd/readall.rb")
      expect(files.grep(%r{/vendor/})).to be_empty
      false
    end

    described_class.new(["--syntax"]).run

    expect(Homebrew).to have_failed
  end

  sig { params(files: T::Array[Pathname], intel: T::Boolean).returns(T::Boolean) }
  def valid_linux_tap?(files, intel: false)
    combinations = T.let([[:linux, :arm]], T::Array[[Symbol, Symbol]])
    combinations << [:linux, :intel] if intel
    Homebrew::SimulateSystem.with(os: :linux) do
      Readall.valid_tap?(
        instance_double(Tap, formula_files: [], cask_files: files),
        os_arch_combinations: combinations,
      )
    end
  end

  context "with macOS-only and Linux casks" do
    sig { returns(T::Array[Pathname]) }
    let(:cask_files) do
      macos_only_cask_file = CoreCaskTap.instance.path/"Casks/macos-only-example.rb"
      linux_cask_file = CoreCaskTap.instance.path/"Casks/linux-example.rb"
      macos_only_cask_file.dirname.mkpath
      macos_only_cask_file.write <<~RUBY
        cask "macos-only-example" do
          version "1.0"
          sha256 arm:   "0000000000000000000000000000000000000000000000000000000000000000",
                 intel: "1111111111111111111111111111111111111111111111111111111111111111"
          url "https://example.invalid/x.pkg"
          name "Example"
          desc "macOS-only cask"
          homepage "https://example.invalid/"
          depends_on macos: :ventura
          binary "x"
        end
      RUBY
      linux_cask_file.write <<~RUBY
        cask "linux-example" do
          version "1.0"
          sha256 arm:   "0000000000000000000000000000000000000000000000000000000000000000",
                 intel: "1111111111111111111111111111111111111111111111111111111111111111"
          url "https://example.invalid/x.tar.gz"
          name "Example"
          desc "Linux-supported cask"
          homepage "https://example.invalid/"
          binary "x"
        end
      RUBY
      [macos_only_cask_file, linux_cask_file]
    end

    it "skips macOS-only casks when loading tap casks on Linux", :aggregate_failures do
      success = T.let(false, T::Boolean)
      expect { success = valid_linux_tap?(cask_files) }
        .to output(a_string_matching(/\A(?=.*linux-example)(?!.*macos-only-example).*\z/m)).to_stderr
      expect(success).to be false
    end
  end

  describe "Readall.valid_ruby_syntax?" do
    it "returns true for valid Ruby files", :aggregate_failures do
      file = mktmpdir/"valid.rb"
      file.write "puts 1\n"

      success = T.let(false, T::Boolean)
      expect { success = Readall.valid_ruby_syntax?([file]) }.not_to output.to_stderr
      expect(success).to be true
    end

    it "prints errors for files with invalid syntax", :aggregate_failures do
      file = mktmpdir/"invalid.rb"
      file.write "def foo(\n"

      success = T.let(true, T::Boolean)
      expect { success = Readall.valid_ruby_syntax?([file]) }.to output(/syntax error/).to_stderr
      expect(success).to be false
    end

    it "prints warnings for files with questionable syntax", :aggregate_failures do
      file = mktmpdir/"warning.rb"
      file.write "def foo\n  bar = 1\n  nil\nend\n"

      success = T.let(true, T::Boolean)
      expect { success = Readall.valid_ruby_syntax?([file]) }.to output(/unused variable/).to_stderr
      expect(success).to be false
    end

    context "with invalid Ruby in one of several files" do
      sig { returns(T::Array[Pathname]) }
      let(:files) do
        dir = mktmpdir
        files = (1..9).map do |i|
          file = dir/"valid#{i}.rb"
          file.write "puts #{i}\n"
          file
        end
        bad_file = dir/"invalid.rb"
        bad_file.write "def foo(\n"
        files << bad_file
      end

      it "aggregates failures across parallel worker processes", :aggregate_failures do
        success = T.let(true, T::Boolean)
        expect { success = Readall.valid_ruby_syntax?(files) }.to output(/syntax error/).to_stderr
        expect(success).to be false
      end
    end
  end

  context "with multiple invalid Linux casks" do
    sig { returns(T::Array[Pathname]) }
    let(:cask_files) do
      (1..8).map do |i|
        write_test_file(tap_path/"Casks/linux-example#{i}.rb", <<~RUBY)
          cask "linux-example#{i}" do
            version "1.0"
            sha256 arm: "0000000000000000000000000000000000000000000000000000000000000000"
            url "https://example.invalid/x.tar.gz"
            name "Example"
            desc "Cask missing Linux stanzas"
            homepage "https://example.invalid/"
            binary "x"
          end
        RUBY
      end
    end

    it "validates tap files in parallel worker processes", :aggregate_failures do
      success = T.let(true, T::Boolean)
      expect { success = valid_linux_tap?(cask_files) }
        .to output(a_string_matching(/(?=.*linux-example1\.rb)(?=.*linux-example8\.rb)/m)).to_stderr
      expect(success).to be false
    end
  end

  context "with a nil Linux checksum" do
    sig { returns(T::Array[Pathname]) }
    let(:cask_files) do
      linux_cask_file = write_test_file(tap_path/"Casks/linux-example.rb", <<~RUBY)
        cask "linux-example" do
          version "1.0"
          sha256 arm: "0000000000000000000000000000000000000000000000000000000000000000"
          url "https://example.invalid/x.tar.gz"
          name "Example"
          desc "Linux-supported cask"
          homepage "https://example.invalid/"
          binary "x"
        end
      RUBY
      [linux_cask_file]
    end

    it "explains nil sha256 values when loading tap casks on Linux", :aggregate_failures do
      success = T.let(false, T::Boolean)
      expect { success = valid_linux_tap?(cask_files) }
        .to output(/Missing Linux stanzas.*`depends_on :macos`/m).to_stderr
      expect(success).to be false
    end
  end

  context "with a missing Linux architecture" do
    sig { returns(T::Array[Pathname]) }
    let(:cask_files) do
      cross_os_cask_file = write_test_file(tap_path/"Casks/cross-os-example.rb", <<~RUBY)
        cask "cross-os-example" do
          version "1.0"
          sha256 arm:          "0000000000000000000000000000000000000000000000000000000000000000",
                 intel:        "1111111111111111111111111111111111111111111111111111111111111111",
                 x86_64_linux: "2222222222222222222222222222222222222222222222222222222222222222"
          url "https://example.invalid/x.tar.gz"
          name "Example"
          desc "Cross-OS cask"
          homepage "https://example.invalid/"

          on_macos do
            depends_on macos: :ventura
          end

          binary "x"
        end
      RUBY
      [cross_os_cask_file]
    end

    it "reports Linux architectures missing a checksum despite an `on_macos` macOS dependency", :aggregate_failures do
      success = T.let(false, T::Boolean)
      expect { success = valid_linux_tap?(cask_files) }
        .to output(/Missing Linux stanzas/).to_stderr
      expect(success).to be false
    end
  end

  context "with an explicit architecture restriction" do
    sig { returns(T::Array[Pathname]) }
    let(:cask_files) do
      linux_intel_cask_file = write_test_file(tap_path/"Casks/linux-intel-example.rb", <<~RUBY)
        cask "linux-intel-example" do
          version "1.0"
          sha256 arm:          "0000000000000000000000000000000000000000000000000000000000000000",
                 intel:        "1111111111111111111111111111111111111111111111111111111111111111",
                 x86_64_linux: "2222222222222222222222222222222222222222222222222222222222222222"
          url "https://example.invalid/x.tar.gz"
          name "Example"
          desc "Intel-only-on-Linux cask"
          homepage "https://example.invalid/"

          on_linux do
            depends_on arch: :x86_64
          end

          binary "x"
        end
      RUBY
      [linux_intel_cask_file]
    end

    it "allows Linux architectures excluded by `depends_on arch:`", :aggregate_failures do
      success = T.let(false, T::Boolean)
      expect { success = valid_linux_tap?(cask_files, intel: true) }
        .not_to output.to_stderr
      expect(success).to be true
    end
  end

  context "with a macOS-only Intel cask" do
    sig { returns(T::Array[Pathname]) }
    let(:cask_files) do
      arm_only_linux_cask_file = write_test_file(tap_path/"Casks/arm-only-linux-example.rb", <<~RUBY)
        cask "arm-only-linux-example" do
          version "1.0"
          sha256 arm:   "0000000000000000000000000000000000000000000000000000000000000000",
                 intel: "1111111111111111111111111111111111111111111111111111111111111111"
          url "https://example.invalid/x.tar.gz"
          name "Example"
          desc "macOS-only on Intel cask"
          homepage "https://example.invalid/"

          on_intel do
            depends_on :macos
          end

          binary "x"
        end
      RUBY
      [arm_only_linux_cask_file]
    end

    it "re-evaluates loaded casks for each architecture" do
      expect { valid_linux_tap?(cask_files, intel: true) }
        .to output(a_string_matching(/\A(?!.*Intel)(?=.*Linux on ARM64)/m)).to_stderr
    end
  end
end
