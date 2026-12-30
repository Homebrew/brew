# typed: true
# frozen_string_literal: true

# Some module methods memoise their value for the life of a process, so this
# calls the one named by the first argument twice in a new process and prints
# both values. It deletes the file given as the second argument in between, so
# that the second value can only be the memoised one.
require_relative "../../../../global"
require "utils/github"
require "utils/shared_audits"

memoised_method = {
  "GitHub.user"                      => -> { GitHub.user },
  "SharedAudits.pull_request_author" => -> { SharedAudits.pull_request_author },
}.fetch(ARGV.fetch(0))
values = [memoised_method.call]
File.delete(ARGV.fetch(1)) if ARGV[1]
values << memoised_method.call
puts JSON.generate(values)
