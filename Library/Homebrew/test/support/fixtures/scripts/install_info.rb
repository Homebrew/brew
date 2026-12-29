# typed: true
# frozen_string_literal: true

# `Utils::Path` memoises the `install-info` executable for the life of a
# process, so this adds and removes the info directory entry of the file given
# as the second argument in a new process. It finds the executable of the
# `texinfo` formula, whose `opt_bin` is given as the first argument, or the one
# of the system if that is `/usr/bin`.
require_relative "../../../../global"
require "formula"
require "utils/path"

opt_bin = Pathname(ARGV.fetch(0))

# `/usr/bin/install-info` cannot be added to or removed from the machine that runs the tests.
system_executable = "/usr/bin/install-info"
executable = File.method(:executable?)
File.define_singleton_method(:executable?) do |path|
  next opt_bin.to_s == "/usr/bin" if path == system_executable

  executable.call(path)
end
quiet_system = SystemCommand.method(:quiet_system)
SystemCommand.define_singleton_method(:quiet_system) do |command, *args|
  next puts([command, *args].join(" ")) if command == system_executable

  quiet_system.call(command, *args)
end

# Nor can `texinfo` be installed there.
texinfo = Object.new
texinfo.define_singleton_method(:any_version_installed?) { true }
texinfo.define_singleton_method(:opt_bin) { opt_bin }
Formula.define_singleton_method(:[]) { |_name| texinfo }

info_file = Pathname(ARGV.fetch(1))
Utils::Path.install_info(info_file, verbose: true)
Utils::Path.uninstall_info(info_file, verbose: true)
