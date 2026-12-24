# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    # An old name for the cask.
    sig { returns(T::Array[String]) }
    def old_tokens
      @old_tokens ||= if (t = tap)
        Tap.tap_migration_oldnames(t, token, cask: true) +
          t.cask_reverse_renames.fetch(token, [])
      else
        []
      end
    end

    # Old tokens this cask may still be installed under, leaving out any installed from another tap.
    sig { returns(T::Array[String]) }
    def own_old_tokens
      old_tokens.reject { |old_token| installed_name_from_other_tap(Caskroom.cask_installed_caskfile(old_token)) }
    end

    # The fully-qualified token of this {Cask}.
    #
    # @api internal
    sig { returns(String) }
    def full_token
      return token if (t = tap).nil?
      return token if t.core_cask_tap?

      "#{t.name}/#{token}"
    end

    # Alias for {#full_token}.
    #
    # @api internal
    sig { returns(String) }
    def full_name = full_token
  end
end
