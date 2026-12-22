# typed: strict
# frozen_string_literal: true

require "rubocops/rubocop-cask"

RSpec.describe RuboCop::Cop::Cask::HomepageUrlStyling, :config do
  it "accepts a homepage URL ending with a slash" do
    expect_no_offenses <<~RUBY
      cask 'foo' do
        homepage 'https://foo.brew.sh/'
      end
    RUBY
  end

  it "accepts a homepage URL with a path" do
    expect_no_offenses <<~RUBY
      cask 'foo' do
        homepage 'https://foo.brew.sh/path'
      end
    RUBY
  end

  it "reports an offense when the homepage URL does not end with a slash and has no path" do
    expect_offense <<~RUBY
      cask 'foo' do
        homepage 'https://foo.brew.sh'
                 ^^^^^^^^^^^^^^^^^^^^^ 'https://foo.brew.sh' must have a slash after the domain.
      end
    RUBY

    expect_correction <<~RUBY
      cask 'foo' do
        homepage 'https://foo.brew.sh/'
      end
    RUBY
  end
end
