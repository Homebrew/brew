# typed: true
# frozen_string_literal: true

# Loads the `brew` entry point the way it must not be loaded: with `require`
# from another program instead of as `$PROGRAM_NAME`.
require_relative "../../../../brew"
