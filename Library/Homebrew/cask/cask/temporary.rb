# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    # Private temporary storage for the current cask lifecycle operation.
    # @api internal
    sig { returns(Pathname) }
    def temp
      @temp ||= Pathname(Dir.mktmpdir("cask-#{token}-", HOMEBREW_TEMP))
    end

    # Retain files on failure so an incomplete restoration cannot lose data.
    # @api internal
    sig { params(retain: T::Boolean).void }
    def cleanup_temp(retain: false)
      temporary = @temp
      @temp = nil
      return unless temporary&.exist?

      if retain
        ::Utils::Output.opoo "Temporary files retained at:\n#{temporary}"
      else
        FileUtils.remove_entry_secure(temporary)
      end
    end
  end
end
