# typed: strict
# frozen_string_literal: true

require "etc"
require "os/linux/libstdcxx"

module Test
  module Helper
    # What the tests for Linux expect of their host and macOS lacks, for when
    # `brew tests` runs them on macOS by simulating Linux.
    module SimulatedLinux
      CPUINFO = <<~EOS
        processor	: 0
        BogoMIPS	: 48.00
        Features	: fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid asimdrdm
        CPU implementer	: 0x61
        CPU architecture: 8
        CPU variant	: 0x1
        CPU part	: 0x022
        CPU revision	: 1
      EOS

      module ProcFilesystem
        extend T::Helpers

        requires_ancestor { T.class_of(File) }

        sig {
          params(path: T.any(String, Pathname, Tempfile), args: T.nilable(Integer), options: Object)
            .returns(T.nilable(String))
        }
        def read(path, *args, **options)
          return CPUINFO if path.to_s == "/proc/cpuinfo"

          super
        end
      end

      module SystemCommands
        extend T::Helpers

        requires_ancestor { T.class_of(Utils) }

        sig {
          type_parameters(:U)
            .params(
              args:    T.nilable(T.any(String, Pathname, T::Hash[String, String])),
              options: Object,
              block:   T.nilable(T.proc.params(arg0: IO).returns(T.type_parameter(:U))),
            ).returns(T.any(T.type_parameter(:U), String))
        }
        def popen_read(*args, **options, &block)
          return "ldd (GNU libc) #{OS::LINUX_GLIBC_CI_VERSION}\n" if args == ["/usr/bin/ldd", "--version"]

          # macOS's `strings` always keeps 8-bit bytes, so it lacks the option to ask GNU's to.
          options[:args] = Array(options[:args]) - ["-e", "S"] if args == ["strings"]

          super
        end
      end

      module KernelName
        extend T::Helpers

        requires_ancestor { T.class_of(Etc) }

        sig { returns(T::Hash[Symbol, String]) }
        def uname = super.merge(sysname: "Linux")
      end
    end
  end
end

File.singleton_class.prepend(Test::Helper::SimulatedLinux::ProcFilesystem)
Utils.singleton_class.prepend(Test::Helper::SimulatedLinux::SystemCommands)
Etc.singleton_class.prepend(Test::Helper::SimulatedLinux::KernelName)
OS::Linux::Libstdcxx.system_version = Version.new(OS::LINUX_LIBSTDCXX_CI_VERSION)
# `brew.sh` only sets this on Linux.
ENV["HOMEBREW_LINUX_MINIMUM_GLIBC_VERSION"] ||= "2.17"
