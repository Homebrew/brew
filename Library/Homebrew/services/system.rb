# typed: strict
# frozen_string_literal: true

require "etc"
require "system_command"
require_relative "system/systemctl"
require "utils/output"
require "services/system/launchctl"

module Homebrew
  module Services
    module System
      extend Utils::Output::Mixin

      @user = T.let(nil, T.nilable(String))

      LAUNCHCTL_DOMAIN_ACTION_NOT_SUPPORTED = 125
      MISSING_DAEMON_MANAGER_EXCEPTION_MESSAGE = "`brew services` is supported only on macOS or Linux (with systemd)."

      # Path to launchctl binary.
      sig { returns(T.nilable(Pathname)) }
      def self.launchctl
        @launchctl ||= T.let(which("launchctl"), T.nilable(Pathname))
      end

      class << self
        sig { params(launchctl: T.nilable(Pathname)).returns(T.nilable(Pathname)) }
        attr_writer :launchctl
      end

      # Is this a launchctl system
      sig { returns(T::Boolean) }
      def self.launchctl?
        launchctl.present?
      end

      # Is this a systemd system
      sig { returns(T::Boolean) }
      def self.systemctl?
        Systemctl.executable.present?
      end

      # Whether the current process is running as root.
      sig { returns(T::Boolean) }
      def self.root?
        Process.euid.zero?
      end

      # Current user running `[sudo] brew services`.
      sig { returns(T.nilable(String)) }
      def self.user
        @user ||= ENV["USER"].presence || Utils.safe_popen_read("/usr/bin/whoami").chomp
      end

      sig { params(username: String).returns(T::Boolean) }
      def self.user_exists?(username)
        # Current user must be present
        return true if username == user

        # Check other users
        Etc.getpwnam(username)
        true
      rescue ArgumentError
        false
      end

      # Run at boot.
      sig { returns(Pathname) }
      def self.boot_path
        if launchctl?
          Pathname.new("/Library/LaunchDaemons")
        elsif systemctl?
          Pathname.new("/usr/lib/systemd/system")
        else
          raise UsageError, MISSING_DAEMON_MANAGER_EXCEPTION_MESSAGE
        end
      end

      # Run at login.
      sig { returns(Pathname) }
      def self.user_path
        if launchctl?
          Pathname.new("#{Dir.home}/Library/LaunchAgents")
        elsif systemctl?
          Pathname.new("#{Dir.home}/.config/systemd/user")
        else
          raise UsageError, MISSING_DAEMON_MANAGER_EXCEPTION_MESSAGE
        end
      end

      # If root, return `boot_path`, else return `user_path`.
      sig { returns(Pathname) }
      def self.path
        root? ? boot_path : user_path
      end
    end
  end
end
