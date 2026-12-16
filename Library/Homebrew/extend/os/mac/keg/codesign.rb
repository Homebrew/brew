# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Keg
      sig { params(file: String).void }
      def codesign_patched_binary(file)
        unless ::Hardware::CPU.arm?
          # Intel macOS rejects ruby-macho's ad-hoc signatures on larger
          # binaries and does not require unsigned binaries to be signed,
          # so use `codesign` to re-sign only the binaries whose existing
          # signature our modifications have just broken:
          # https://github.com/Homebrew/brew/issues/23418
          result = system_command("codesign", args: ["--verify", file], print_stderr: false)
          return unless result.stderr.match?(/invalid signature/i)

          odebug "Codesigning #{file}"
          return if SystemCommand.quiet_system("codesign", "--sign", "-", "--force",
                                               "--preserve-metadata=entitlements,requirements,flags,runtime",
                                               file)

          # If codesigning fails, retry on a new inode at a different path.
          # Sign before moving it back, as macOS may restore com.apple.provenance
          # at the original path.
          Dir::Tmpname.create("workaround") do |tmppath|
            FileUtils.cp file, tmppath

            odebug "Codesigning (2nd try) #{file}"
            result = system_command("codesign", args: [
              "--sign", "-", "--force",
              "--preserve-metadata=entitlements,requirements,flags,runtime",
              tmppath
            ], print_stderr: false)
            FileUtils.mv tmppath, file if result.success?
          ensure
            FileUtils.rm_f tmppath
          end
          return if result.success?

          onoe <<~EOS
            Failed applying an ad-hoc signature to #{file}:
            #{result.stderr}
          EOS
          return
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

        # Codesigning shells out on Intel and hashes every page of the file on
        # Apple Silicon, so parallelise it across files.
        queue = Queue.new
        files.each { queue << it }
        queue.close
        Array.new([files.length, ::Hardware::CPU.cores].min) do
          Thread.new do
            while (file = queue.pop)
              # Signing rewrites the file, which may not be user-writable.
              Utils::Path.ensure_writable(file) { codesign_patched_binary(file.to_s) }
            end
          end
        end.each(&:join)
      end
    end
  end
end
