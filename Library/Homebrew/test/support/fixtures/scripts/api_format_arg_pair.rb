# typed: true
# frozen_string_literal: true

# Signatures are only checked in a process started with `HOMEBREW_SORBET_RUNTIME`,
# so this prints what `Homebrew::API::FormulaStruct.format_arg_pair` does without
# them with the JSON array given as the first argument.
require_relative "../../../../global"
require "api"

begin
  puts JSON.generate(Homebrew::API::FormulaStruct.format_arg_pair(JSON.parse(ARGV.fetch(0)), last: {}))
rescue ArgumentError => e
  puts e.message
end
