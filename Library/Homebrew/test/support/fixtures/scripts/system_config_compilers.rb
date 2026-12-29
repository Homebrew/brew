# typed: true
# frozen_string_literal: true

# `SystemConfig` memoises the compiler versions for the life of a process, so
# this prints them as a new process sees them without developer tools and once
# it is initialised again with them.
require_relative "../../../../global"
require "json"
require "system_config"

compiler_versions = -> { [SystemConfig.clang.to_s, SystemConfig.clang_build.to_s] }

# The developer tools cannot be removed from the machine that runs the tests.
DevelopmentTools.define_singleton_method(:installed?) { false }
without_developer_tools = compiler_versions.call

DevelopmentTools.define_singleton_method(:installed?) { true }
DevelopmentTools.define_singleton_method(:clang_version) { Version.new("17.0.0") }
DevelopmentTools.define_singleton_method(:clang_build_version) { Version.new("1700.6.3.2") }
SystemConfig.initialize

puts JSON.generate(without_developer_tools:, initialised_again: compiler_versions.call)
