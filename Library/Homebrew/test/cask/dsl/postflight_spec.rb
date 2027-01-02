# typed: true
# frozen_string_literal: true

require "test/cask/dsl/shared_examples/base"
require "test/cask/dsl/shared_examples/staged"

RSpec.describe Cask::DSL::Postflight, :cask do
  subject(:dsl) { described_class.new(cask, fake_system_command) }

  let(:cask) { Cask::CaskLoader.from_path(cask_path("basic-cask")) }
  let(:fake_system_command) { class_double(SystemCommand) }

  it_behaves_like Cask::DSL::Base

  it_behaves_like Cask::Staged

  it "raises NoMethodError for a method that is not part of the DSL" do
    expect { dsl.no_such_method }
      .to raise_error(NoMethodError, "undefined method 'no_such_method' for Cask 'basic-cask'")
  end

  it "does not respond to methods that are not part of the DSL" do
    expect(dsl).not_to respond_to(:no_such_method)
  end

  it "cannot set ownership without knowing the current user" do
    file = mktmpdir/"file"
    FileUtils.touch file
    allow(User).to receive(:current).and_return(nil)

    expect { dsl.set_ownership(file) }.to raise_error(
      Cask::CaskError, "Cannot determine the current user to change the ownership of paths required by basic-cask."
    )
  end
end
