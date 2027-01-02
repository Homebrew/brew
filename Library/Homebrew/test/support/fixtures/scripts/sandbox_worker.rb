# typed: true
# frozen_string_literal: true

require "fcntl"

# Runs the script given as the first argument as `$PROGRAM_NAME`, holding the
# descriptor that `Sandbox#capture` passes to its workers so that the script
# does not start sandboxes of its own.
sandbox_inheritance_fd = 198
File.open(File.expand_path("../../../../sandbox.rb", __dir__)) do |inheritance|
  next if inheritance.fcntl(Fcntl::F_DUPFD, sandbox_inheritance_fd) == sandbox_inheritance_fd

  abort "File descriptor #{sandbox_inheritance_fd} is already in use."
end

$PROGRAM_NAME = ARGV.shift
load $PROGRAM_NAME
