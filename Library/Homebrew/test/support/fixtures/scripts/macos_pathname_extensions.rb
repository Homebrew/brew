# typed: true
# frozen_string_literal: true

# `Pathname.activate_extensions!` changes `Pathname` for the rest of a process,
# so this prints what a new one makes of the binary given as the first argument.
require_relative "../../../../global"
require "json"
require "macho"

binary = Pathname(ARGV.fetch(0))
mach_o_before = binary.is_a?(MachOShim)
Pathname.activate_extensions!

puts JSON.generate(mach_o_before:, mach_o_executable: binary.is_a?(MachOShim) && binary.mach_o_executable?)
