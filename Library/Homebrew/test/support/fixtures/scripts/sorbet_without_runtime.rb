# typed: true
# frozen_string_literal: true

# `standalone/sorbet.rb` only replaces the `T` helpers in a process started
# without `HOMEBREW_SORBET_RUNTIME`, so this prints what one of them returns
# there.
require_relative "../../../../standalone"

puts T.assert_type!("unchecked", String)
