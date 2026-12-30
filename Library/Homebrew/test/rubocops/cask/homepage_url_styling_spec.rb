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

  it "accepts a homepage URL with a path and a URL in its query" do
    expect_no_offenses <<~RUBY
      cask 'foo' do
        homepage 'https://foo.brew.sh/path?u=https://bar.brew.sh'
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

  it "reports an offense but does not correct a homepage URL with an interpolated domain and no path" do
    expect_offense <<~'RUBY'
      cask 'foo' do
        homepage "https://#{token}.brew.sh"
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^ 'https://#{token}.brew.sh' must have a slash after the domain.
      end
    RUBY

    expect_no_corrections
  end

  it "reports an offense when an interpolated homepage URL has no slash after the domain" do
    expect_offense <<~'RUBY'
      cask 'foo' do
        homepage "https://foo.brew.sh?version=#{version}"
                 ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ 'https://foo.brew.sh?version=#{version}' must have a slash after the domain.
      end
    RUBY

    expect_correction <<~'RUBY'
      cask 'foo' do
        homepage "https://foo.brew.sh/?version=#{version}"
      end
    RUBY
  end
end
