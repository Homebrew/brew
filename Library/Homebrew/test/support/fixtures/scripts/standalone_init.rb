# typed: true
# frozen_string_literal: true

# Loads `standalone/init.rb` as the first file of a process, as every entry
# point does, and prints what it set up.
require_relative "../../../../standalone/init"
require "json"

puts JSON.generate(
  warnings:                 Warning.categories.select { |category| Warning[category] },
  skip_initial_gem_install: ENV.fetch("HOMEBREW_SKIP_INITIAL_GEM_INSTALL", nil),
)
