# typed: true
# frozen_string_literal: true

require "cleanup"

RSpec.describe Homebrew::Cleanup, :needs_linux do
  subject(:cleanup) { described_class.new }

  let(:vendor_dir) { HOMEBREW_LIBRARY/"Homebrew/vendor" }
  let(:portable_ruby_version) { (HOMEBREW_LIBRARY_PATH/"vendor/portable-ruby-version").read.chomp }
  let(:portable_ruby) { vendor_dir/"portable-ruby/#{portable_ruby_version}" }

  before do
    (vendor_dir/"bundle/ruby").mkpath
    (vendor_dir/"portable-ruby-version").write portable_ruby_version
    portable_ruby.mkpath
  end

  after do
    FileUtils.rm_rf HOMEBREW_LIBRARY/"Homebrew"
  end

  it "keeps Portable Ruby when there is one for this processor, even with a system Ruby" do
    allow(cleanup).to receive(:which).and_return(Pathname.new(RUBY_PATH))

    cleanup.cleanup_portable_ruby

    expect(portable_ruby).to exist
  end
end
