# typed: true
# frozen_string_literal: true

# `OS::Mac` memoises the macOS version and the developer tools it finds for the
# life of a process, so this prints them as a new process sees them.
require_relative "../../../../global"
require "json"

# A package receipt cannot be removed from the machine that runs the tests.
OS::Mac.define_singleton_method(:pkgutil_info) { |_id| "" } if ARGV.include?("--without-package-receipts")

puts JSON.generate(
  macos_full_version: OS::Mac.full_version.to_s,
  xcode_prefix:       OS::Mac::Xcode.prefix&.to_s,
  xcode_version_null: OS::Mac::Xcode.version.null?,
  clt_version_null:   OS::Mac::CLT.version.null?,
)
