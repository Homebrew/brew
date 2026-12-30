# typed: strict
# frozen_string_literal: true

require "readall"

RSpec.describe Readall do
  sig { returns(Tap) }
  let(:tap) { Tap.fetch("homebrew/foo") }

  sig { params(body: String).returns(Pathname) }
  def write_formula(body = 'url "https://brew.sh/foo-1.0.tgz"')
    write_test_file(tap.formula_dir/"foo.rb", <<~RUBY)
      class Foo < Formula
        #{body}
      end
    RUBY
  end

  describe "::valid_aliases?" do
    sig { params(alias_name: String).returns(Pathname) }
    def alias_of_foo(alias_name)
      alias_file = tap.alias_dir/alias_name
      alias_file.dirname.mkpath
      FileUtils.ln_s write_formula, alias_file
      alias_file
    end

    it "accepts a symlink to a formula with another name" do
      alias_of_foo("bar")

      expect(described_class.valid_aliases?(tap.alias_dir, tap.formula_dir)).to be(true)
    end

    it "reports an alias that is not a symlink", :aggregate_failures do
      alias_file = write_test_file(tap.alias_dir/"bar", "")

      expect { expect(described_class.valid_aliases?(tap.alias_dir, tap.formula_dir)).to be(false) }
        .to output("Error: Non-symlink alias: #{alias_file}\n").to_stderr
    end

    it "reports an alias with the name of a formula", :aggregate_failures do
      alias_file = alias_of_foo("foo")

      expect { expect(described_class.valid_aliases?(tap.alias_dir, tap.formula_dir)).to be(false) }
        .to output("Error: Formula duplicating alias: #{alias_file}\n").to_stderr
    end
  end

  describe "::valid_formulae?" do
    sig { params(file: Pathname).void }
    def validate_for_linux_twice_and_macos_once(file)
      [[:linux, :arm], [:linux, :arm], [:macos, :arm]].each do |system, arch|
        bottle_tag = Utils::Bottles::Tag.new(system:, arch:)
        expect(described_class.valid_formulae?(tap, bottle_tag:, files: [file])).to be(true)
      end
    end

    it "reads a formula with `on_system` blocks once for each bottle tag" do
      file = write_formula <<~RUBY
        url "https://brew.sh/foo-1.0.tgz"
        on_linux { keg_only "it is only needed on Linux" }
      RUBY
      expect(Formulary).to receive(:load_formula).twice.and_call_original

      validate_for_linux_twice_and_macos_once(file)
    end

    it "reads a formula without `on_system` blocks only once" do
      file = write_formula
      expect(Formulary).to receive(:load_formula).once.and_call_original

      validate_for_linux_twice_and_macos_once(file)
    end

    it "re-raises an interrupt" do
      file = write_formula
      allow(Formulary).to receive(:load_formula).and_raise(Interrupt)

      expect { described_class.valid_formulae?(tap, files: [file]) }.to raise_error(Interrupt)
    end
  end

  describe "::valid_tap?" do
    it "reads formulae only for the current system with `no_simulate`", :aggregate_failures, :every_os do
      file = write_formula('raise "broken formula"')

      expect do
        expect(described_class.valid_tap?(tap, no_simulate: true, formula_files: [file], cask_files: [])).to be(false)
      end.to output("Error: Invalid formula (): #{file}\nbroken formula\n").to_stderr
    end
  end

  describe "::valid_casks?" do
    it "re-raises an interrupt while reading a cask for Linux" do
      allow(Cask::CaskLoader).to receive(:from_tap_path).and_raise(Interrupt)

      expect { described_class.valid_casks?(tap, os_name: :linux, files: [tap.cask_dir/"foo.rb"]) }
        .to raise_error(Interrupt)
    end
  end

  describe "::valid_ruby_syntax?" do
    it "reports worker processes that exit without a result", :aggregate_failures do
      worker_count = 2
      files_per_worker = 4
      files = Array.new(worker_count * files_per_worker) { |i| Pathname("file#{i}.rb") }
      parent_pid = Process.pid
      allow(Hardware::CPU).to receive(:cores).and_return(worker_count)
      allow(RubyVM::InstructionSequence).to receive(:compile_file) { exit! if Process.pid != parent_pid }

      expect { expect(described_class.valid_ruby_syntax?(files)).to be(false) }
        .to output("Error: readall worker exited unexpectedly!\n" * worker_count).to_stderr
    end

    context "when the worker processes are stopped by an exception", :fork_coverage do
      sig { returns(T::Array[Pathname]) }
      let(:files) { Array.new(8) { |i| Pathname("file#{i}.rb") } }

      before { allow(Hardware::CPU).to receive(:cores).and_return(2) }

      it "treats interrupted workers as failures without reporting them", :aggregate_failures do
        allow(RubyVM::InstructionSequence).to receive(:compile_file).and_raise(Interrupt)

        expect { expect(described_class.valid_ruby_syntax?(files)).to be(false) }.not_to output.to_stderr
      end

      it "reports the exception of each worker", :aggregate_failures do
        allow(RubyVM::InstructionSequence).to receive(:compile_file).and_raise(RuntimeError, "readall_spec failure")

        expect { expect(described_class.valid_ruby_syntax?(files)).to be(false) }
          .to output(/readall_spec failure.*readall_spec failure/m).to_stderr
      end
    end
  end
end
