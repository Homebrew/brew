# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Diagnostic
      module Checks
        MANAGEMENT_LAUNCHER = ::Pathname.new("/Library/PrivilegedHelperTools/brew").freeze
        # Keep in sync with package/scripts/install-launcher.
        MANAGEMENT_LAUNCHER_VERSION = 1

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_outdated_management_launcher
          return if HOMEBREW_PREFIX.to_s != HOMEBREW_MACOS_ARM_DEFAULT_PREFIX
          return if MANAGEMENT_LAUNCHER.symlink? || !MANAGEMENT_LAUNCHER.file?

          header = MANAGEMENT_LAUNCHER.binread(128).to_s
          return unless header.start_with?("#!/bin/bash -p\n# Homebrew management launcher\n")
          return if header[/^# Version: (\d+)$/, 1].to_i >= MANAGEMENT_LAUNCHER_VERSION

          ::Homebrew::Diagnostic::Finding.new(
            "The Homebrew management launcher is outdated.\n#{MANAGEMENT_LAUNCHER}",
            remediation: <<~EOS,
              From a fresh, trusted checkout of https://github.com/Homebrew/brew
              outside /opt/homebrew, replace USER with the expected owner and run
                sudo ./package/scripts/install-launcher USER
              Alternatively, ask an administrator to reinstall the latest Homebrew package.
            EOS
          )
        rescue Errno::EACCES, Errno::ENOENT
          nil
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_homebrew_prefix_in_sandbox
          require "sandbox"

          return if ::Sandbox.nested_sandbox?
          return unless ::Sandbox.use_for?("checking Homebrew's files", warn_without_sandbox: false)
          return if ::Sandbox.for_operation.capture(
            "/bin/cat",
            args:         [HOMEBREW_LIBRARY_PATH/"sandbox_operation.rb"],
            must_succeed: false,
            print_stderr: false,
            timeout:      10,
          ).success?

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Homebrew's files are not readable inside the macOS sandbox.
              Cannot install formulae or casks in this configuration.
            EOS
            remediation: <<~EOS,
              macOS privacy restrictions can block access to external or network drives
              and protected folders, even when your terminal can access them.
              Reinstall Homebrew on an internal disk outside protected folders such as
              Desktop, Documents and Downloads.
              Symlinking or mounting a blocked drive at #{HOMEBREW_PREFIX} does not help.
            EOS
          )
        rescue SystemCallError, RuntimeError
          ::Homebrew::Diagnostic::Finding.new(<<~EOS)
            Could not check Homebrew's files inside the macOS sandbox.
            Check Homebrew's sandbox setup and temporary directory permissions,
            then rerun `brew doctor`.
          EOS
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_filesystem_case_sensitive
          dirs_to_check = [
            HOMEBREW_PREFIX,
            HOMEBREW_REPOSITORY,
            HOMEBREW_CELLAR,
            HOMEBREW_TEMP,
          ]
          case_sensitive_dirs = dirs_to_check.select do |dir|
            # We select the dir as being case-sensitive if either the UPCASED or the
            # downcased variant is missing.
            # Of course, on a case-insensitive fs, both exist because the os reports so.
            # In the rare situation when the user has indeed a downcased and an upcased
            # dir (e.g. /TMP and /tmp) this check falsely thinks it is case-insensitive
            # but we don't care because: 1. there is more than one dir checked, 2. the
            # check is not vital and 3. we would have to touch files otherwise.
            upcased = ::Pathname.new(dir.to_s.upcase)
            downcased = ::Pathname.new(dir.to_s.downcase)
            dir.exist? && !(upcased.exist? && downcased.exist?)
          end
          return if case_sensitive_dirs.empty?

          volumes = Volumes.new
          case_sensitive_vols = case_sensitive_dirs.map do |case_sensitive_dir|
            volumes.get_mounts(case_sensitive_dir)
          end
          case_sensitive_vols.uniq!

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              The filesystem on #{case_sensitive_vols.join(",")} appears to be case-sensitive.
              The default macOS filesystem is case-insensitive. Please report any apparent problems.
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_for_multiple_volumes
          return unless HOMEBREW_CELLAR.exist?

          volumes = Volumes.new

          # Find the volumes for the TMP folder & HOMEBREW_CELLAR
          real_cellar = HOMEBREW_CELLAR.realpath
          where_cellar = volumes.index_of real_cellar

          begin
            tmp = ::Pathname.new(Dir.mktmpdir("doctor", HOMEBREW_TEMP))
            begin
              real_tmp = tmp.realpath.parent
              where_tmp = volumes.index_of real_tmp
            ensure
              Dir.delete tmp.to_s
            end
          rescue
            return
          end

          return if where_cellar == where_tmp

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Your Cellar and TEMP directories are on different volumes.
              macOS won't move relative symlinks across volumes unless the target file already
              exists. Formulae known to be affected by this are Git and Narwhal.
            EOS
            tier:        2,
            remediation: <<~EOS,
              You should set the `$HOMEBREW_TEMP` environment variable to a suitable
              directory on the same volume as your Cellar.
            EOS
          )
        end
      end
    end
  end
end
