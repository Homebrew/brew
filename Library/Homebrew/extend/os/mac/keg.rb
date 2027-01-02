# typed: strict
# frozen_string_literal: true

require "system_command"

module OS
  module Mac
    module Keg
      include SystemCommand::Mixin

      module ClassMethods
        sig { returns(T::Array[String]) }
        def keg_link_directories
          @keg_link_directories ||= T.let([*super, "Frameworks"].freeze, T.nilable(T::Array[String]))
        end

        sig { returns(T::Array[::Pathname]) }
        def must_exist_subdirectories
          @must_exist_subdirectories ||= T.let(with_frameworks_directory(super), T.nilable(T::Array[::Pathname]))
        end

        sig { returns(T::Array[::Pathname]) }
        def must_exist_directories
          @must_exist_directories ||= T.let(with_frameworks_directory(super), T.nilable(T::Array[::Pathname]))
        end

        sig { returns(T::Array[::Pathname]) }
        def must_be_writable_directories
          @must_be_writable_directories ||= T.let(with_frameworks_directory(super), T.nilable(T::Array[::Pathname]))
        end

        private

        sig { params(directories: T::Array[::Pathname]).returns(T::Array[::Pathname]) }
        def with_frameworks_directory(directories)
          (directories + [HOMEBREW_PREFIX/"Frameworks"]).sort.uniq.freeze
        end
      end

      sig { params(id: String, file: MachOShim, write: T::Boolean).returns(T::Boolean) }
      def change_dylib_id(id, file, write: true)
        return false if file.dylib_id == id

        require_relocation!
        odebug "Changing dylib ID of #{file}\n  from #{file.dylib_id}\n    to #{id}"
        file.change_dylib_id(id, strict: false, write:)
        true
      rescue MachO::MachOError
        onoe <<~EOS
          Failed changing dylib ID of #{file}
            from #{file.dylib_id}
              to #{id}
        EOS
        raise
      end

      sig { params(old: String, new: String, file: MachOShim, write: T::Boolean).returns(T::Boolean) }
      def change_install_name(old, new, file, write: true)
        return false if old == new

        require_relocation!
        odebug "Changing install name in #{file}\n  from #{old}\n    to #{new}"
        file.change_install_name(old, new, strict: false, write:)
        true
      rescue MachO::MachOError
        onoe <<~EOS
          Failed changing install name in #{file}
            from #{old}
              to #{new}
        EOS
        raise
      end

      sig { params(old: String, new: String, file: MachOShim, write: T::Boolean).returns(T::Boolean) }
      def change_rpath(old, new, file, write: true)
        return false if old == new

        require_relocation!
        odebug "Changing rpath in #{file}\n  from #{old}\n    to #{new}"
        file.change_rpath(old, new, strict: false, write:)
        true
      rescue MachO::MachOError
        onoe <<~EOS
          Failed changing rpath in #{file}
            from #{old}
              to #{new}
        EOS
        raise
      end

      sig { params(rpath: String, file: MachOShim, write: T::Boolean).returns(T::Boolean) }
      def delete_rpath(rpath, file, write: true)
        odebug "Deleting rpath #{rpath} in #{file}"
        !file.delete_rpath(rpath, strict: false, write:).nil?
      rescue MachO::MachOError
        onoe <<~EOS
          Failed deleting rpath #{rpath} in #{file}
        EOS
        raise
      end

      sig { returns(T::Array[MachOShim]) }
      def binary_executable_or_library_files = mach_o_files

      sig { void }
      def prepare_debug_symbols
        binary_executable_or_library_files.each do |file|
          file = file.to_s
          odebug "Extracting symbols #{file}"

          result = system_command("dsymutil", args: [file], print_stderr: false)
          next if result.success?

          # If it fails again, error out
          ofail <<~EOS
            Failed to extract symbols from #{file}:
            #{result.stderr}
          EOS
        end
      end

      # Needed to make symlink permissions consistent on macOS and Linux for
      # reproducible bottles.
      sig { void }
      def consistent_reproducible_symlink_permissions!
        path.find do |file|
          file.lchmod 0777 if file.symlink?
        end
      end

      CODESIGN_ARGS = ["--sign", "-", "--force", "--preserve-metadata=entitlements,requirements,flags,runtime"].freeze
      private_constant :CODESIGN_ARGS

      sig { params(file: String).void }
      def codesign_patched_binary(file)
        if (resources = framework_code_resources(file))
          # Only codesign can seal the framework's resources. Signing a
          # temporary copy of the executable alone would lose that seal.
          odebug "Codesigning #{file}"
          result = T.let(nil, T.nilable(SystemCommand::Result))
          Utils::Path.ensure_writable(resources) do
            result = system_command("codesign", args: [*CODESIGN_ARGS, file], print_stderr: false)
          end
        elsif !::Hardware::CPU.arm?
          # Intel macOS rejects ruby-macho's ad-hoc signatures on larger
          # binaries and does not require unsigned binaries to be signed,
          # so use `codesign` to re-sign only the binaries whose existing
          # signature our modifications have just broken:
          # https://github.com/Homebrew/brew/issues/23418
          result = system_command("codesign", args: ["--verify", file], print_stderr: false)
          return unless result.stderr.match?(/invalid signature/i)

          odebug "Codesigning #{file}"
          return if SystemCommand.quiet_system("codesign", *CODESIGN_ARGS, file)

          # If codesigning fails, retry on a new inode at a different path.
          # Sign before moving it back, as macOS may restore com.apple.provenance
          # at the original path.
          Dir::Tmpname.create("workaround") do |tmppath|
            FileUtils.cp file, tmppath

            odebug "Codesigning (2nd try) #{file}"
            result = system_command("codesign", args: [*CODESIGN_ARGS, tmppath], print_stderr: false)
            FileUtils.mv tmppath, file if result.success?
          ensure
            FileUtils.rm_f tmppath
          end
        end

        if result
          return if result.success?

          onoe <<~EOS
            Failed applying an ad-hoc signature to #{file}:
            #{result.stderr}
          EOS
          # Even without a resource seal, Apple Silicon needs a valid executable signature.
          return unless ::Hardware::CPU.arm?
        end

        require "macho"

        odebug "Codesigning #{file}"
        MachO.codesign! file
      rescue MachO::CodeSigningError => e
        onoe <<~EOS
          Failed applying an ad-hoc signature to #{file}:
          #{e.message}
        EOS
      end

      sig { params(files: T::Array[::Pathname]).void }
      def codesign_patched_binaries(files)
        return if files.empty?

        frameworks, binaries = files.partition { |file| framework_code_resources(file.to_s) }
        sign = lambda do |file|
          # Signing rewrites the file, which may not be user-writable.
          Utils::Path.ensure_writable(file) { codesign_patched_binary(file.to_s) }
        end

        # Codesigning shells out on Intel and hashes every page of the file on
        # Apple Silicon, so parallelise it across files.
        queue = Queue.new
        binaries.each { queue << it }
        queue.close
        Array.new([binaries.length, ::Hardware::CPU.cores].min) do
          Thread.new do
            while (file = queue.pop)
              sign.call(file)
            end
          end
        end.each(&:join)

        # Signing nested code changes the resources sealed by its enclosing framework.
        frameworks.sort_by { |file| -file.to_s.count("/") }.each(&sign)
      end

      private

      sig { params(file: String).returns(T.nilable(String)) }
      def framework_code_resources(file)
        return unless FRAMEWORK_RX.match?(file)

        resources = "#{File.dirname(file)}/_CodeSignature/CodeResources"
        resources if File.file?(resources)
      end
    end
  end
end

Keg.singleton_class.prepend(OS::Mac::Keg::ClassMethods)
Keg.prepend(OS::Mac::Keg)
