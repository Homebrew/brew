# typed: strict
# frozen_string_literal: true

require "keg_relocate"

RSpec.describe Keg do
  sig { returns(Keg) }
  subject(:keg) { described_class.new(HOMEBREW_CELLAR/"foo/1.0.0") }

  before { (HOMEBREW_CELLAR/"foo/1.0.0").mkpath }

  specify "#detect_cxx_stdlibs finds none in a keg without binaries", :every_os do
    expect(keg.detect_cxx_stdlibs).to eq []
  end
end
