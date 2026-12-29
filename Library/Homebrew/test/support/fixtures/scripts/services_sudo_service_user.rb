# typed: true
# frozen_string_literal: true

# `Homebrew::Services::Cli.sudo_service_user=` sets the user for the life of a
# process, so this sets and prints it in a new process.
require_relative "../../../../global"
require "services/cli"

Homebrew::Services::Cli.sudo_service_user = ARGV.fetch(0)
puts Homebrew::Services::Cli.sudo_service_user
