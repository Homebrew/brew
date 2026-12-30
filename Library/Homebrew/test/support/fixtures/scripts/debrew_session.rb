# typed: true
# frozen_string_literal: true

# Fails the way a formula's `install` does inside a `Debrew` session and reports
# whether execution continued afterwards. The session's menu takes its choices
# from the arguments, which leaves standard input to the IRB session: Ruby would
# otherwise read IRB's input ahead while it reads a choice from the same pipe.
require_relative "../../../../global"
require "debrew"
require "stringio"

FailingBuild = Struct.new(:name) do
  def install = raise("#{name} failed to build")
end

$stdin = StringIO.new(ARGV.join("\n"))
Debrew.debrew { FailingBuild.new("testball").install }
puts "Continued after the error."
