# typed: strict
# frozen_string_literal: true

module Homebrew
  module Install
    sig { void }
    def self.warn_on_build_from_source
      return if Homebrew::EnvConfig.developer?

      opoo "building from source is not supported!"
      Diagnostic.support_tiers << 3
    end

    sig { params(all_fatal: T::Boolean).void }
    def self.perform_preinstall_checks_once(all_fatal: false)
      @perform_preinstall_checks_once ||= T.let({}, T.nilable(T::Hash[T::Boolean, TrueClass]))
      @perform_preinstall_checks_once[all_fatal] ||= begin
        perform_preinstall_checks(all_fatal:)
        true
      end
    end

    sig { params(cc: T.nilable(String)).void }
    def self.check_cc_argv(cc)
      return unless cc

      opoo "You passed `--cc=#{cc}`."
      Diagnostic.support_tiers << 3
    end

    sig { params(all_fatal: T::Boolean).void }
    def self.perform_build_from_source_checks(all_fatal: false)
      Diagnostic.checks(:fatal_build_from_source_checks)
      Diagnostic.checks(:build_from_source_checks, fatal: all_fatal)
    end

    sig { void }
    def self.global_post_install; end

    sig { void }
    def self.check_prefix; end

    sig { params(all_fatal: T::Boolean).void }
    def self.perform_preinstall_checks(all_fatal: false)
      check_prefix
      check_cpu
      attempt_directory_creation
      Diagnostic.checks(:supported_configuration_checks, fatal: all_fatal)
      Diagnostic.checks(:preinstall_checks, fatal: false)
      Diagnostic.checks(:fatal_preinstall_checks)
    end

    sig { void }
    def self.attempt_directory_creation
      Keg.must_exist_directories.each do |dir|
        FileUtils.mkdir_p(dir) unless dir.exist?
      rescue
        nil
      end
    end
    private_class_method :attempt_directory_creation

    sig { void }
    def self.check_cpu
      return unless Hardware::CPU.ppc?

      odie <<~EOS
        Sorry, Homebrew does not support your computer's CPU architecture!
        For PowerPC Mac (PPC32/PPC64BE) support, see:
          #{Formatter.url("https://github.com/mistydemeo/tigerbrew")}
      EOS
    end
    private_class_method :check_cpu
  end
end
