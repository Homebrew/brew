# typed: strict
# frozen_string_literal: true

require "bundle"
require "bundle/extensions/go"
require "bundle/extensions/winget"

RSpec.describe Homebrew::Bundle::Extension do
  describe "::cleanup_supported?" do
    it "is false unless an extension names its cleanup heading" do
      expect(described_class.cleanup_supported?).to be(false)
    end
  end

  describe "::uninstall_package!" do
    it "is not implemented for an extension that cleans up all its packages in one step" do
      expect { Homebrew::Bundle::Go.uninstall_package!("example.com/tool") }
        .to raise_error(NotImplementedError, "Homebrew::Bundle::Go must override `uninstall_package!` or `cleanup!`.")
    end
  end

  describe "::install_package!" do
    it "is not implemented for an extension that replaces the whole installation" do
      expect { Homebrew::Bundle::Winget.install_package!("Example.App") }
        .to raise_error(NotImplementedError,
                        "Homebrew::Bundle::Winget must override `install_package!` or `install!`.")
    end
  end
end
