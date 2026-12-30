# typed: true
# frozen_string_literal: true

require "build_environment"

RSpec.describe BuildEnvironment do
  let(:env) { described_class.new }

  describe "#<<" do
    it "returns itself" do
      expect(env << :foo).to be env
    end
  end

  describe "#merge" do
    it "returns itself" do
      expect(env.merge([])).to be env
    end
  end

  describe "#std?" do
    it "returns true if the environment contains :std" do
      env << :std
      expect(env).to be_std
    end

    it "returns false if the environment does not contain :std" do
      expect(env).not_to be_std
    end
  end

  describe "::dump" do
    it "prints the build variables that are set and resolves a symlinked compiler" do
      clang = mktmpdir/"clang"
      FileUtils.touch clang
      cc = mktmpdir/"cc"
      cc.make_symlink(clang)

      expect { described_class.dump({ "CC" => cc.to_s, "MAKEFLAGS" => "-j4", "UNRELATED" => "1" }) }
        .to output("CC: #{cc} => #{clang.realpath}\nMAKEFLAGS: -j4\n").to_stdout
    end

    it "omits the compiler variables when the compiler is Homebrew's" do
      env = { "CC" => "clang", "CXX" => "clang++", "HOMEBREW_CC" => "clang", "MAKEFLAGS" => "-j4" }

      expect { described_class.dump(env) }.to output("HOMEBREW_CC: clang\nMAKEFLAGS: -j4\n").to_stdout
    end
  end

  describe BuildEnvironment::DSL do
    let(:build_environment_dsl) do
      klass = described_class
      Class.new do
        extend(klass)
      end
    end

    context "with a single argument" do
      subject(:build_env) do
        Class.new(build_environment_dsl) do
          T.bind(self, BuildEnvironment::DSL)
          env :std
        end
      end

      it(:env) { expect(build_env.env).to be_std }
    end
  end
end
