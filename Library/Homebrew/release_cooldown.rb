# typed: strict
# frozen_string_literal: true

require "time"

module Homebrew
  RELEASE_COOLDOWN_DAYS = 1

  # CI sets `HOMEBREW_RELEASE_COOLDOWN_NOW` to the same time for every job in a
  # run so that all bottles of a formula resolve the same dependency versions.
  sig { returns(T.nilable(String)) }
  def self.release_cooldown_cutoff
    now = ENV["HOMEBREW_RELEASE_COOLDOWN_NOW"].presence
    return unless now

    seconds_per_day = 24 * 60 * 60
    (Time.iso8601(now).utc - (RELEASE_COOLDOWN_DAYS * seconds_per_day)).iso8601
  end
end
