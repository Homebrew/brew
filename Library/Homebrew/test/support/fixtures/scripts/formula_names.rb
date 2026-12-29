# typed: true
# frozen_string_literal: true

# `Formula` memoises its names and aliases for the life of a process, so this
# prints them as a new process sees them.
require_relative "../../../../global"
require "formula"

puts JSON.generate(names: Formula.names, aliases: Formula.aliases)
