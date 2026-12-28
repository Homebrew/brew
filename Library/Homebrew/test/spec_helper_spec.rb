# typed: strict
# frozen_string_literal: true

return unless ENV["HOMEBREW_SORBET_RUNTIME"]
return if ENV["HOMEBREW_SORBET_RECURSIVE"] != "1"

RSpec.describe T do
  it "rejects incorrectly typed arrays without doubles" do
    expect { described_class.let(JSON.parse("[1]"), T::Array[String]) }.to raise_error(TypeError)
  end

  it "rejects invalid elements alongside a matching double" do
    values = [instance_double(Formula), 1]
    expect { described_class.let(values, T::Array[Formula]) }.to raise_error(TypeError)
  end

  it "allows matching doubles in nested collections" do
    values = { "formulae" => [instance_double(Formula)] }
    expect { described_class.let(values, T::Hash[String, T::Array[Formula]]) }.not_to raise_error
  end

  it "rejects verifying doubles of the wrong class" do
    expect { described_class.let(instance_double(Version), Formula) }.to raise_error(TypeError)
  end

  it "preserves failures without an expected type" do
    expect { described_class.must(nil) }.to raise_error(TypeError, /Passed `nil` into T.must/)
  end
end
