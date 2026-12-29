# typed: true
# frozen_string_literal: true

# Starts the IRB session that `Debrew` offers, which reads from standard input,
# within the binding of an object and reports when the session has ended.
require_relative "../../../../global"
require "debrew/irb"

SessionSubject = Struct.new(:name) do
  def session_binding = binding
end

IRB.start_within(SessionSubject.new(ARGV.fetch(0)).session_binding)
puts "Left IRB."
