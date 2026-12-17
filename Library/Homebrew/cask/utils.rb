# typed: strict
# frozen_string_literal: true

require "on_system"
require "utils/user"
require "open3"
require "utils/output"
require "cask/utils/permissions"

module Cask
  # Helper functions for various cask operations.
  module Utils
    extend ::Utils::Output::Mixin

    BUG_REPORTS_URL = "https://github.com/Homebrew/homebrew-cask#reporting-bugs"
    FULL_DISK_ACCESS_TCC_PATH = "~/Library/Application Support/com.apple.TCC"

    sig { params(access: String).returns(String) }
    def self.privacy_security_preference_pane(access)
      navigation_path = if OnSystem.os_condition_met?(:monterey, :or_older)
        "System Preferences → Security & Privacy → Privacy"
      else
        "System Settings → Privacy & Security"
      end

      "#{navigation_path} → #{access}"
    end

    sig { returns(T::Boolean) }
    def self.full_disk_access_enabled?
      File.readable?(File.expand_path(FULL_DISK_ACCESS_TCC_PATH))
    end

    sig { params(path: Pathname).returns(T::Boolean) }
    def self.path_occupied?(path)
      path.exist? || path.symlink?
    end

    sig { params(name: String).returns(String) }
    def self.token_from(name)
      name.downcase
          .gsub("+", "-plus-")
          .gsub(/[ _·•]/, "-")
          .gsub(/[^\w@-]/, "")
          .gsub(/--+/, "-")
          .delete_prefix("-")
          .delete_suffix("-")
    end
  end
end
