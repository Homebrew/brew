# typed: strict
# frozen_string_literal: true

module OS
  module Mac
    module Diagnostic
      module Checks
        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_for_emudhra_certificates
          # GitHub Actions runner images still include these roots.
          return if GitHub::Actions.env_set?

          script = (HOMEBREW_LIBRARY_PATH/"utils/emudhra_certificates.rb").to_s.shellescape
          certificate_trust_check(
            "/etc/ssl/cert.pem",
            # Keep root names in sync with utils/emudhra_certificates.rb.
            root_names:   ["emSign ECC Root CA - G3", "AAA Certificate Services"],
            advisory_url: "https://support.apple.com/en-us/149555",
            script:,
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_for_non_prefixed_findutils
          findutils = ::Formula["findutils"]
          return unless findutils.any_version_installed?

          gnubin = %W[#{findutils.opt_libexec}/gnubin #{findutils.libexec}/gnubin]
          default_names = Tab.for_name("findutils").with? "default-names"
          return if !default_names && !paths.intersect?(gnubin)

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              Putting non-prefixed findutils in your path can cause python builds to fail.
            EOS
          )
        rescue FormulaUnavailableError
          nil
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_for_gettext
          find_relative_paths("lib/libgettextlib.dylib",
                              "lib/libintl.dylib",
                              "include/libintl.h")
          return if @found.empty?

          # Our gettext formula will be caught by check_linked_keg_only_brews
          gettext = begin
            Formulary.factory("gettext")
          rescue
            nil
          end

          if gettext&.linked_keg&.directory?
            allowlist = ["#{HOMEBREW_CELLAR}/gettext"]
            if ::Hardware::CPU.physical_cpu_arm64?
              allowlist += %W[
                #{HOMEBREW_MACOS_ARM_DEFAULT_PREFIX}/Cellar/gettext
                #{HOMEBREW_DEFAULT_PREFIX}/Cellar/gettext
              ]
            end

            return if @found.all? do |path|
              realpath = ::Pathname.new(path).realpath.to_s
              realpath.start_with?(*allowlist)
            end
          end

          ::Homebrew::Diagnostic::Finding.new(
            <<~EOS,
              gettext files detected at a system prefix.
              These files can cause compilation and link failures, especially if they
              are compiled with improper architectures.
            EOS
            remediation: append_indented_list(@found, <<~EOS),
              Consider removing these files:
            EOS
          )
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_for_iconv
          find_relative_paths("lib/libiconv.dylib", "include/iconv.h")
          return if @found.empty?

          libiconv = begin
            Formulary.factory("libiconv")
          rescue
            nil
          end
          if libiconv&.linked_keg&.directory?
            unless libiconv&.keg_only?
              ::Homebrew::Diagnostic::Finding.new(
                <<~EOS,
                  The linked `libiconv` formula conflicts with macOS's `libiconv`
                  and causes builds to fail.
                EOS
                remediation: ::Homebrew::Diagnostic::Finding::Remediation.new(commands: ["brew unlink libiconv"]),
              )
            end
          else
            ::Homebrew::Diagnostic::Finding.new(
              <<~EOS,
                libiconv files detected at a system prefix other than /usr.
                Homebrew doesn't provide a libiconv formula and expects to link against
                the system version in /usr. libiconv in other prefixes can cause
                compile or link failure, especially if compiled with improper
                architectures. macOS itself never installs anything to /usr/local so
                it was either installed by a user or some other third party software.
              EOS
              remediation: append_indented_list(@found, <<~EOS),
                Consider removing these files:
              EOS
            )
          end
        end

        sig { returns(T.nilable(::Homebrew::Diagnostic::Finding)) }
        def check_pkgconf_macos_sdk_mismatch
          mismatch = Homebrew::Pkgconf.macos_sdk_mismatch
          return unless mismatch

          ::Homebrew::Diagnostic::Finding.new(
            Homebrew::Pkgconf.mismatch_warning_message(mismatch),
          )
        end
      end
    end
  end
end
