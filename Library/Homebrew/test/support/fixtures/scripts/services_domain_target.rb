# typed: true
# frozen_string_literal: true

# `Homebrew::Services::System.domain_target` warns only once for the life of a
# process, so this prints the domain target twice as a new process sees it.
require_relative "../../../../global"
require "services/system"

# Whoever is logged in at the console owns `/dev/console`, which the caller
# cannot arrange, so `--other-console-owner` reports another user instead.
if ARGV.include?("--other-console-owner")
  other_console_owner = Struct.new(:uid).new(Process.uid + 1)
  stat = File.method(:stat)
  File.define_singleton_method(:stat) do |path|
    next other_console_owner if path == "/dev/console"

    stat.call(path)
  end
end

2.times { puts Homebrew::Services::System.domain_target }
