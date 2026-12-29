# typed: true
# frozen_string_literal: true

# Loads the helpers that `brew irb` and `brew ruby` add to `String` and `Symbol`
# and prints what they load for the formula and the cask named in the arguments.
require_relative "../../../../global"
require "brew_irb_helpers"

formula_name = ARGV.fetch(0)
cask_token = ARGV.fetch(1)
appdir = ARGV.fetch(2)

puts formula_name.f.full_name
puts formula_name.to_sym.f(:stable).version
puts cask_token.c.token
puts cask_token.to_sym.c(config: { explicit: { appdir: } }).config.appdir
