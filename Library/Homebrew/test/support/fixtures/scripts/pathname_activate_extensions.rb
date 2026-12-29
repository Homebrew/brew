# typed: true
# frozen_string_literal: true

# `Pathname.activate_extensions!` changes `Pathname` for the rest of a process,
# so this writes the file given as the first argument from a new one.
require_relative "../../../../global"

Pathname.activate_extensions!
Pathname(ARGV.fetch(0)).write("written")
