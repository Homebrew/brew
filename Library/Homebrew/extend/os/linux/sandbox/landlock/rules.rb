# typed: strict
# frozen_string_literal: true

class Sandbox
  class Landlock
    sig { void }
    def apply!
      abi = supported_abi

      attributes, handled_access_fs, allowed_write_access_fs = ruleset_attributes(abi)
      ruleset_fd = self.class.landlock_create_ruleset(attributes, attributes.bytesize, 0)
      raise_system_call_error("landlock_create_ruleset") if ruleset_fd.negative?

      begin
        add_device_rules(ruleset_fd, abi, handled_access_fs, allowed_write_access_fs)

        socket_directory = @socket_directory
        if @deny_all_network && abi >= 9 && socket_directory
          add_path_rule(ruleset_fd, socket_directory, ACCESS_FS_RESOLVE_UNIX)
        end
        @readable_paths.each do |path|
          allowed_access = File.directory?(path) ? READ_ACCESS_FS : FILE_READ_ACCESS_FS
          add_path_rule(ruleset_fd, path, allowed_access)
        rescue Errno::ENOENT
          nil
        end
        @writable_paths.each do |path|
          allowed_access = if File.directory?(path)
            allowed_write_access_fs
          else
            allowed_write_access_fs & FILE_WRITE_ACCESS_FS
          end
          add_path_rule(ruleset_fd, path, allowed_access & handled_access_fs)
        end

        raise_system_call_error("prctl") if self.class.set_no_new_privileges.negative?
        if self.class.landlock_restrict_self(ruleset_fd, 0).negative?
          raise_system_call_error("landlock_restrict_self")
        end
      ensure
        close_file_descriptor(ruleset_fd)
      end
    end

    sig { params(abi: Integer).returns([String, Integer, Integer]) }
    def ruleset_attributes(abi)
      allowed_access_fs = WRITE_ACCESS_FS
      allowed_access_fs |= ACCESS_FS_REFER if abi >= MINIMUM_ABI
      allowed_access_fs |= ACCESS_FS_TRUNCATE if abi >= MINIMUM_TRUNCATE_ABI
      handled_access_fs = allowed_access_fs
      # IOCTL_DEV is available from ABI 5 and deliberately remains absent from
      # allowed path rules, denying device ioctls opened inside the sandbox:
      # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#ioctl-support
      handled_access_fs |= ACCESS_FS_IOCTL_DEV if abi >= 5
      handled_access_fs |= READ_ACCESS_FS if @deny_read
      handled_access_fs |= ACCESS_FS_RESOLVE_UNIX if @deny_all_network && abi >= 9

      # Optional ruleset fields are appended as `__u64` members, so only pass
      # the prefix needed for features supported by the running kernel.
      attributes = [handled_access_fs]
      if @deny_all_network && abi >= MINIMUM_NETWORK_ABI
        handled_access_net = ACCESS_NET_BIND_TCP | ACCESS_NET_CONNECT_TCP
        handled_access_net |= ACCESS_NET_BIND_UDP | ACCESS_NET_CONNECT_SEND_UDP if abi >= MINIMUM_FULL_NETWORK_ABI
        attributes << handled_access_net
        attributes << SCOPE_ABSTRACT_UNIX_SOCKET if abi >= 6
      end

      [attributes.pack("Q*"), handled_access_fs, allowed_access_fs]
    end

    private

    sig { returns(Integer) }
    def supported_abi
      abi = self.class.abi_version
      if !abi || abi < MINIMUM_ABI
        raise self.class.failure_reason || "Landlock ABI #{MINIMUM_ABI} or later is required."
      end

      if @warn_incomplete_network
        network_restrictions = if abi >= MINIMUM_NETWORK_ABI
          "Applying the network restrictions supported by this kernel."
        else
          "This kernel cannot restrict network access."
        end
        opoo "Landlock ABI #{MINIMUM_FULL_NETWORK_ABI} or later is required to deny all network access; " \
             "found ABI #{abi}. #{network_restrictions}"
      end

      abi
    end

    sig {
      params(ruleset_fd: Integer, abi: Integer, handled_access_fs: Integer, allowed_write_access_fs: Integer).void
    }
    def add_device_rules(ruleset_fd, abi, handled_access_fs, allowed_write_access_fs)
      # PTY allocation opens `/dev/ptmx` read-write, then configures its
      # dynamically allocated `/dev/pts/*` endpoint with device ioctls:
      # https://github.com/torvalds/linux/blob/master/drivers/tty/pty.c
      # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#ioctl-support
      pty_access = ACCESS_FS_WRITE_FILE
      pty_access |= ACCESS_FS_IOCTL_DEV if abi >= 5
      pty_access |= ACCESS_FS_READ_FILE if @deny_read

      # `/dev/full` is Linux's standard ENOSPC test device. Opening it with
      # `fopen(..., "w")` also requires Landlock's truncate right:
      # https://github.com/torvalds/linux/blob/master/drivers/char/mem.c
      # POSIX shared memory and message queues use `/dev/shm` and
      # `/dev/mqueue`. These grants retain normal kernel permissions but do
      # not provide a private IPC namespace:
      # https://github.com/bminor/glibc/blob/master/sysdeps/posix/shm-directory.c
      # https://www.kernel.org/doc/html/latest/filesystems/mqueue.html
      device_path_rules = {
        "/dev/full"   => FILE_WRITE_ACCESS_FS,
        "/dev/mqueue" => allowed_write_access_fs | (@deny_read ? ACCESS_FS_READ_FILE : 0),
        "/dev/ptmx"   => pty_access,
        "/dev/pts"    => pty_access,
        "/dev/shm"    => allowed_write_access_fs,
        "/dev/tty"    => pty_access,
      }
      device_path_rules.each do |path, allowed_access|
        next unless File.exist?(path)

        add_path_rule(ruleset_fd, path, allowed_access & handled_access_fs)
      end
    end

    sig { params(ruleset_fd: Integer, path: String, allowed_access: Integer).void }
    def add_path_rule(ruleset_fd, path, allowed_access)
      path_fd = open_path(path)
      result = self.class.landlock_add_rule(
        ruleset_fd,
        RULE_PATH_BENEATH,
        # The packed UAPI struct has no padding or reserved field: one `__u64`
        # access mask followed by one `__s32` file descriptor.
        [allowed_access, path_fd].pack("Ql"),
        0,
      )
      raise_system_call_error("landlock_add_rule") if result.negative?
    ensure
      close_file_descriptor(path_fd) if path_fd
    end
  end
end
