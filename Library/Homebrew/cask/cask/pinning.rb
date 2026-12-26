# typed: strict
# frozen_string_literal: true

module Cask
  class Cask
    sig { void }
    def pin
      return unless (installed_version = self.installed_version)

      versioned_path = caskroom_path/installed_version
      return unless versioned_path.exist?

      HOMEBREW_PINNED_CASKS.mkpath
      return if pinned?

      pin_path.unlink if pin_path.file? || pin_path.symlink?
      pin_path.make_relative_symlink(versioned_path)
    end

    sig { void }
    def unpin
      pin_path.unlink if pin_path.symlink?
      ::Utils::Path.rmdir_if_possible(HOMEBREW_PINNED_CASKS)
    end

    sig { returns(T::Boolean) }
    def pinned?
      pin_path.symlink? && pin_path.exist?
    end

    sig { returns(T::Boolean) }
    def pinnable?
      return false unless (installed_version = self.installed_version)

      (caskroom_path/installed_version).exist?
    end

    sig { returns(T.nilable(String)) }
    def pinned_version
      ::Utils::Path.resolved_path(pin_path).basename.to_s if pinned?
    end

    sig { returns(Pathname) }
    def pin_path
      HOMEBREW_PINNED_CASKS/token
    end
  end
end
