# typed: true
# frozen_string_literal: true

require "extend/ENV"
require "extend/ENV/std"

RSpec.describe Stdenv do
  subject(:env) { {}.extend(EnvActivation).extend(described_class) }

  let(:f) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

  # Deprecated methods keep working for a formula loaded from a keg, e.g. to test or reinstall it.
  def call_from_keg_formula(method)
    keg_formula = HOMEBREW_CELLAR/"foo/1.0/.brew/foo.rb"
    RubyVM::InstructionSequence.compile("->(env) { env.#{method} }", keg_formula.to_s).eval.call(env)
  end

  describe "#setup_build_environment" do
    it "searches Homebrew's headers and libraries" do
      env.setup_build_environment

      expect(env).to include(
        "CPATH"        => "#{HOMEBREW_PREFIX}/include",
        "LIBRARY_PATH" => "#{HOMEBREW_PREFIX}/lib",
        "LD_RUN_PATH"  => "#{HOMEBREW_PREFIX}/lib",
      )
    end

    it "searches the formula's own headers and libraries first" do
      env.setup_build_environment(formula: f, cc: "gcc")

      expect(env).to include(
        "CPATH"        => "#{f.include}:#{HOMEBREW_PREFIX}/include",
        "LIBRARY_PATH" => "#{f.lib}:#{HOMEBREW_PREFIX}/lib",
        "LD_RUN_PATH"  => "#{f.lib}:#{HOMEBREW_PREFIX}/lib",
      )
    end
  end

  describe "#libxml2" do
    it "adds libxml2's headers to the preprocessor flags" do
      allow(Formula).to receive(:[]).with("libxml2").and_return(f)

      call_from_keg_formula(:libxml2)

      expect(env["CPPFLAGS"]).to eq("-I#{f.include}/libxml2")
    end

    it "leaves the preprocessor flags alone when libxml2 is unavailable" do
      allow(Formula).to receive(:[]).with("libxml2").and_raise(FormulaUnavailableError.new("libxml2"))

      call_from_keg_formula(:libxml2)

      expect(env["CPPFLAGS"]).to be_nil
    end
  end
end
