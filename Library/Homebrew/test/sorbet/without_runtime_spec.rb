# typed: strict
# frozen_string_literal: true

require "cask/cask_loader"
require "dependency"
require "formulary"
require "search"
require "utils/github"

RSpec.describe T::Sig::WithoutRuntime do
  describe "::sig" do
    it "is only given signatures whose types exist" do
      # These signatures are not checked at runtime because code such as this may not be loaded yet.
      ["cmd/desc", "cmd/search", "patchelf"].each { |file| require file }
      builder = Class.new do
        [:abstract, :bind, :checked, :final, :overridable, :override, :params, :returns, :type_parameters,
         :void].each do |method|
          define_method(method) { |*, **| self }
        end
      end.new

      signatures = Test::WithoutRuntimeSignatures.signatures
      expect { signatures.each { |signature| builder.instance_exec(&signature) } }.not_to raise_error
    end
  end
end
