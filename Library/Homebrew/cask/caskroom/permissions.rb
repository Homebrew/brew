# typed: strict
# frozen_string_literal: true

module Cask
  module Caskroom
    sig { void }
    def self.ensure_caskroom_exists
      return if path.exist?

      if !path.parent.writable? && !ENV.key?("SUDO_ASKPASS") && $stdout.tty? && SystemCommand.sudo_available?
        ohai "Creating Caskroom directory: #{path}",
             "We'll set permissions properly so we won't need sudo in the future."
      end

      SystemCommand.run("mkdir", args: ["-p", path], sudo: nil)
      mode = "g+rwx"
      mode = "go-w" if expected_caskroom_group == shared_caskroom_group || expected_caskroom_group.match?(/\A\d+\z/)
      SystemCommand.run("chmod", args: [mode, path], sudo: nil)
      SystemCommand.run("chown", args: [User.current.to_s, path], sudo: nil)

      chgrp_path(path, nil) unless caskroom_group_correct?(path)
    end

    sig { returns(T.nilable(String)) }
    def self.shared_caskroom_group
      "staff"
    end

    sig { params(path: Pathname, sudo: T.nilable(T::Boolean)).void }
    def self.chgrp_path(path, sudo)
      SystemCommand.run("chgrp", args: [expected_caskroom_group, path], sudo:)
    end

    sig { params(path: Pathname).returns(T::Boolean) }
    def self.caskroom_group_correct?(path)
      group = expected_caskroom_group
      return path.stat.gid == group.to_i if group.match?(/\A\d+\z/)

      group = Etc.getgrnam(group)
      return false if group.nil?

      path.stat.gid == group.gid
    end

    @expected_caskroom_group = T.let(nil, T.nilable(String))

    class << self
      sig { params(expected_caskroom_group: T.nilable(String)).void }
      attr_writer :expected_caskroom_group
    end

    sig { returns(String) }
    def self.expected_caskroom_group
      if !Homebrew::EnvConfig.no_sudo? && (group = Etc.getgrnam("admin")) && Process.groups.include?(group.gid)
        return "admin"
      end

      Etc.getgrgid(Process.egid)&.name || Process.egid.to_s
    rescue ArgumentError
      Process.egid.to_s
    end
  end
end
