# typed: true
# frozen_string_literal: true

# Runs `utils/lock_sh/ruby_lock_file_descriptor.rb` with a descriptor for the
# file given as the first argument, as `utils/lock.sh` does with one opened by
# the shell.
ARGV.replace([IO.sysopen(ARGV.fetch(0), "w").to_s])

$PROGRAM_NAME = File.expand_path("../../../../utils/lock_sh/ruby_lock_file_descriptor.rb", __dir__)
load $PROGRAM_NAME
