# typed: true
# frozen_string_literal: true

# `OS::Linux` memoises what it detects of the host for the life of a process,
# so this prints one of those details as a new process sees it.
require_relative "../../../../global"
require "json"
require "os/linux/glibc"
require "os/linux/libstdcxx"

detected = case ARGV.fetch(0)
when "languages"
  OS::Linux.languages
when "glibc_version"
  OS::Linux::Glibc.version.to_s
when "glibc_system_version_without_ldd_output"
  # `/usr/bin/ldd` cannot be replaced on the machine that runs the tests.
  Utils.define_singleton_method(:popen_read) { |*_args, **_options| "" }
  OS::Linux::Glibc.system_version.to_s
when "libstdcxx_system_path"
  # Nor can its dynamic linker.
  OS::Linux::Ld.system_ld_so = Pathname(ARGV.fetch(1))
  OS::Linux::Libstdcxx.system_path&.to_s
end

puts JSON.generate(detected)
