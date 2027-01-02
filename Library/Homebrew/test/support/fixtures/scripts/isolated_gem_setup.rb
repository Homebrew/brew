# typed: true
# frozen_string_literal: true

# Runs `Utils::GemSetup` in a bare process against the throwaway `Library`
# directory given as the first argument, so that it reads and writes vendored
# gems there instead of in the real repository.
require "rbconfig"

library = Pathname(ARGV.fetch(0)).realpath
abort "Refusing to run against a real Homebrew library." if (library/"Homebrew/brew.rb").exist?
gem_home = library/"Homebrew/vendor/bundle/ruby/#{RbConfig::CONFIG.fetch("ruby_version")}"
abort "Refusing to run without a fake `bundle` executable." unless (gem_home/"bin/bundle").executable?

# This isolated entry point stands in for `standalone/init.rb`, which would
# use the real library. Its stand-ins are defined dynamically so that RuboCop
# does not report the originals as duplicates of them.
Object.const_set(:HOMEBREW_LIBRARY_PATH, (library/"Homebrew").freeze)
Object.const_set(:Homebrew, Module.new).const_set(:FastBootRequire, Module.new do
  define_singleton_method(:from_rubylibdir) { |feature| require(feature) }
end)

ENV["HOMEBREW_LIBRARY"] = library.to_s
# Bundler looks for a `Gemfile` from the working directory upwards.
Dir.chdir(HOMEBREW_LIBRARY_PATH)
# Only the throwaway library above makes it safe to go past this guard.
ENV.delete("HOMEBREW_TESTS")

require_relative "../../../../utils/gem_setup"

case ARGV.fetch(1)
when "install"
  only_warn_on_failure = !ARGV.delete("--only-warn-on-failure").nil?
  setup_path = ARGV.delete("--no-setup-path").nil?
  # This is the test of it, confined to the throwaway library.
  # rubocop:disable Homebrew/InstallBundlerGems
  Utils::GemSetup.install_bundler_gems!(only_warn_on_failure:, setup_path:, groups: ARGV.drop(2))
  # rubocop:enable Homebrew/InstallBundlerGems
  puts %w[GEM_HOME BUNDLE_GEMFILE].map { |variable| "#{variable}=#{ENV.fetch(variable, nil)}" }.join(" ")
when "forget"
  Utils::GemSetup.forget_user_gem_groups!
when "output"
  [:ohai, :opoo, :odie].each do |helper|
    Homebrew.define_singleton_method(helper) { |message| puts "Homebrew.#{helper}: #{message}" }
  end
  Utils::GemSetup.ohai_if_defined("installing")
  Utils::GemSetup.opoo_if_defined("install failed")
  Utils::GemSetup.odie_if_defined("cannot continue")
end
