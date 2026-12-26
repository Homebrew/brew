# typed: strict
# frozen_string_literal: true

require "fileutils"
require "env_config"
require "utils/output"
require "extend/os/linux/sandbox/backend"

class Sandbox
  class Landlock < LinuxBackend
    include Utils::Output::Mixin

    # Keep these constants and structure layouts in sync with Linux's Landlock UAPI:
    # https://github.com/torvalds/linux/blob/master/include/uapi/linux/landlock.h
    CREATE_RULESET_VERSION = 1
    RULE_PATH_BENEATH = 1

    # Linux's `prctl(2)` operation and `open(2)` flags come from these UAPI headers:
    # https://github.com/torvalds/linux/blob/master/include/uapi/linux/prctl.h
    # https://github.com/torvalds/linux/blob/master/include/uapi/asm-generic/fcntl.h
    PR_SET_NO_NEW_PRIVS = 38
    O_PATH = 010000000
    O_CLOEXEC = 02000000

    # Landlock has no dedicated libc wrappers, so call `syscall(2)` as documented:
    # https://man7.org/linux/man-pages/man2/landlock_create_ruleset.2.html
    # Homebrew's x86_64 and arm64 Linux architectures both use these numbers:
    # https://github.com/torvalds/linux/blob/master/arch/x86/entry/syscalls/syscall_64.tbl
    # https://github.com/torvalds/linux/blob/master/include/uapi/asm-generic/unistd.h
    CREATE_RULESET_SYSCALL = 444
    ADD_RULE_SYSCALL = 445
    RESTRICT_SELF_SYSCALL = 446

    ACCESS_FS_EXECUTE = 0x0001
    ACCESS_FS_WRITE_FILE = 0x0002
    ACCESS_FS_READ_FILE = 0x0004
    ACCESS_FS_READ_DIR = 0x0008
    ACCESS_FS_REMOVE_DIR = 0x0010
    ACCESS_FS_REMOVE_FILE = 0x0020
    ACCESS_FS_MAKE_CHAR = 0x0040
    ACCESS_FS_MAKE_DIR = 0x0080
    ACCESS_FS_MAKE_REG = 0x0100
    ACCESS_FS_MAKE_SOCK = 0x0200
    ACCESS_FS_MAKE_FIFO = 0x0400
    ACCESS_FS_MAKE_BLOCK = 0x0800
    ACCESS_FS_MAKE_SYM = 0x1000
    ACCESS_FS_REFER = 0x2000
    ACCESS_FS_TRUNCATE = 0x4000
    ACCESS_FS_IOCTL_DEV = 0x8000
    ACCESS_FS_RESOLVE_UNIX = 0x10000

    ACCESS_NET_BIND_TCP = 0x01
    ACCESS_NET_CONNECT_TCP = 0x02
    ACCESS_NET_BIND_UDP = 0x04
    ACCESS_NET_CONNECT_SEND_UDP = 0x08
    SCOPE_ABSTRACT_UNIX_SOCKET = 0x01
    # ABI 2 is the first version that can permit cross-directory renames and
    # links, which earlier ABIs always deny for sandboxed processes:
    # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#previous-limitations
    MINIMUM_ABI = 2
    # File truncation cannot be restricted before ABI 3, letting sandboxed
    # processes truncate files outside allowed write paths. Every profile
    # needs write isolation, so unlike `@deny_all_network` there is no
    # profile-specific check that could gate a warning:
    # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#previous-limitations
    MINIMUM_TRUNCATE_ABI = 3
    # TCP bind and connect restrictions were added in ABI 4:
    # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#network-flags
    MINIMUM_NETWORK_ABI = 4
    # UDP controls required to block all network access were added in ABI 10:
    # https://www.kernel.org/doc/html/latest/userspace-api/landlock.html#network-flags
    MINIMUM_FULL_NETWORK_ABI = 10

    write_access_fs = (ACCESS_FS_WRITE_FILE | ACCESS_FS_REMOVE_DIR | ACCESS_FS_REMOVE_FILE | ACCESS_FS_MAKE_CHAR |
    ACCESS_FS_MAKE_DIR | ACCESS_FS_MAKE_REG | ACCESS_FS_MAKE_SOCK | ACCESS_FS_MAKE_FIFO |
    ACCESS_FS_MAKE_BLOCK | ACCESS_FS_MAKE_SYM)
    WRITE_ACCESS_FS = T.let(write_access_fs.freeze, Integer)
    FILE_WRITE_ACCESS_FS = T.let((ACCESS_FS_WRITE_FILE | ACCESS_FS_TRUNCATE).freeze, Integer)
    FILE_READ_ACCESS_FS = T.let((ACCESS_FS_EXECUTE | ACCESS_FS_READ_FILE).freeze, Integer)
    READ_ACCESS_FS = T.let((FILE_READ_ACCESS_FS | ACCESS_FS_READ_DIR).freeze, Integer)
    private_constant :CREATE_RULESET_VERSION, :RULE_PATH_BENEATH, :PR_SET_NO_NEW_PRIVS, :O_PATH, :O_CLOEXEC,
                     :CREATE_RULESET_SYSCALL, :ADD_RULE_SYSCALL, :RESTRICT_SELF_SYSCALL,
                     :ACCESS_FS_EXECUTE, :ACCESS_FS_WRITE_FILE, :ACCESS_FS_READ_FILE, :ACCESS_FS_READ_DIR,
                     :ACCESS_FS_REMOVE_DIR, :ACCESS_FS_REMOVE_FILE, :ACCESS_FS_MAKE_CHAR, :ACCESS_FS_MAKE_DIR,
                     :ACCESS_FS_MAKE_REG, :ACCESS_FS_MAKE_SOCK, :ACCESS_FS_MAKE_FIFO, :ACCESS_FS_MAKE_BLOCK,
                     :ACCESS_FS_MAKE_SYM, :ACCESS_FS_REFER, :ACCESS_FS_TRUNCATE, :ACCESS_FS_RESOLVE_UNIX,
                     :ACCESS_FS_IOCTL_DEV,
                     :ACCESS_NET_BIND_TCP, :ACCESS_NET_CONNECT_TCP, :ACCESS_NET_BIND_UDP,
                     :ACCESS_NET_CONNECT_SEND_UDP, :SCOPE_ABSTRACT_UNIX_SOCKET, :MINIMUM_ABI,
                     :MINIMUM_TRUNCATE_ABI, :MINIMUM_NETWORK_ABI, :MINIMUM_FULL_NETWORK_ABI,
                     :WRITE_ACCESS_FS, :FILE_WRITE_ACCESS_FS, :FILE_READ_ACCESS_FS, :READ_ACCESS_FS

    sig { params(profile: SandboxProfile).void }
    def initialize(profile)
      super
      @writable_paths = T.let([], T::Array[String])
      @readable_paths = T.let([], T::Array[String])
      @socket_directory = T.let(nil, T.nilable(String))
      @deny_all_network = T.let(false, T::Boolean)
      @warn_incomplete_network = T.let(false, T::Boolean)
      @deny_read = T.let(false, T::Boolean)
    end

    sig { params(args: T::Array[T.any(String, ::Pathname)], tmpdir: String).returns(T::Array[T.any(String, ::Pathname)]) }
    def command(args, tmpdir)
      paths = writable_paths
      @writable_paths = paths.keys | [File::NULL, tmpdir]
      @writable_paths.each { |path| prepare_writable_path(path, paths.fetch(path, :subpath)) }
      denied_read_paths = self.denied_read_paths
      @readable_paths = readable_paths(denied_read_paths)
      @deny_read = denied_read_paths.any?
      @deny_all_network = deny_all_network?
      # Children cannot update the parent's cache, so reserve the warning before forking.
      abi = self.class.abi_version
      @warn_incomplete_network = @deny_all_network && !abi.nil? && abi < MINIMUM_FULL_NETWORK_ABI &&
                                 Utils::Output.claim_warning("Landlock incomplete network denial")
      @socket_directory = tmpdir
      args
    end
  end

  require_relative "landlock/support"
  require_relative "landlock/syscalls"
  require_relative "landlock/rules"
  require_relative "landlock/paths"
end
