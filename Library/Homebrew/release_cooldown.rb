# typed: strict
# frozen_string_literal: true

require "time"

module Homebrew
  RELEASE_COOLDOWN_DAYS = 1

  sig { returns(T.nilable(String)) }
  def self.release_cooldown_cutoff
    pinned_now = Homebrew::EnvConfig.release_cooldown_now
    return unless pinned_now

    pinned_now = "#{pinned_now}Z" unless pinned_now.match?(/(?:Z|T.*[+-]\d{2}(?::?\d{2})?)\z/i)
    seconds_per_day = 24 * 60 * 60
    now = [Time.iso8601(pinned_now), Time.now].min
    (now.utc - (RELEASE_COOLDOWN_DAYS * seconds_per_day)).iso8601
  end
end
