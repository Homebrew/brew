# typed: true
# frozen_string_literal: true

# Loads the real `startup/config.rb`, which the test load path replaces with
# `test/support/lib/startup/config.rb`, and prints the constants it defines.
require "json"
require "rbconfig"
require_relative "../../../../startup/ruby_path"
require_relative "../../../../startup/config"

puts JSON.generate({
  HOMEBREW_BREW_FILE:, HOMEBREW_PREFIX:, HOMEBREW_CELLAR:, HOMEBREW_CACHE:, HOMEBREW_TEMP:, HOMEBREW_REPOSITORY:,
  HOMEBREW_LIBRARY:, HOMEBREW_SHIMS_PATH:, HOMEBREW_DATA_PATH:, HOMEBREW_LINKED_KEGS:, HOMEBREW_PINNED_KEGS:,
  HOMEBREW_PINNED_CASKS:, HOMEBREW_LOCKS:, HOMEBREW_TEMP_CELLAR:, HOMEBREW_TEMP_CASKROOM:, HOMEBREW_CASKROOM:,
  HOMEBREW_CACHE_FORMULA:, HOMEBREW_LOGS:, HOMEBREW_TAP_DIRECTORY:, HOMEBREW_RUBY_EXEC_ARGS:, HOMEBREW_ALIASES:
})
