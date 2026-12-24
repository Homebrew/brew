# typed: strict
# frozen_string_literal: true

module Cask
  class Download
    sig { override.returns(T::Boolean) }
    def downloaded_and_valid?
      return false unless super

      quarantine(cached_download)
      true
    end

    sig { override.params(filename: Pathname).void }
    def verify_download_integrity(filename)
      verify_has_sha

      if no_checksum_defined? && !official_cask_tap?
        opoo "No checksum defined for cask '#{@cask}', skipping verification."
        return
      end

      super
    end

    private

    sig { void }
    def verify_has_sha
      return if @cask.sha256.is_a?(Checksum)

      missing_for_platform = @cask.sha256.nil? && (@cask.on_system_blocks_exist? || @cask.loaded_from_api?)
      return if !@require_sha && !missing_for_platform

      unless @require_sha
        raise CaskError, <<~EOS
          Cask '#{@cask}' does not have a sha256 checksum defined for this platform.
          Add an appropriate `depends_on` stanza if the cask does not support this platform.
        EOS
      end

      raise CaskError, <<~EOS
        Cask '#{@cask}' does not have a sha256 checksum defined.
        This means you have the #{Formatter.identifier("--require-sha")} option set, perhaps in your `$HOMEBREW_CASK_OPTS`.
      EOS
    end

    sig { params(path: Pathname).void }
    def quarantine(path)
      Quarantine.cask!(cask: @cask, download_path: path)
    end

    sig { returns(T::Boolean) }
    def official_cask_tap?
      tap = @cask.tap
      return false if tap.blank?

      tap.official?
    end

    sig { returns(T::Boolean) }
    def no_checksum_defined?
      @cask.sha256 == :no_check
    end

    sig { override.returns(T::Boolean) }
    def silence_checksum_missing_error?
      no_checksum_defined? && official_cask_tap?
    end
  end
end
