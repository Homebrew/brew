# typed: strict
# frozen_string_literal: true

module Homebrew
  module Trust
    sig { params(name: String, path: Pathname).void }
    def self.require_trusted_formula!(name, path)
      return if Homebrew::EnvConfig.no_require_tap_trust?
      return unless (tap = tap_from_path(path))
      return if trusted_tap?(tap)

      full_name = "#{tap.name}/#{::Utils.name_from_full_name(name)}"
      return if trusted?(:formula, full_name)
      return if explicitly_allowed?(:formula, full_name, tap)

      raise_untrusted!(:formula, full_name, tap)
    end

    sig { params(token: String, path: Pathname, tap: T.nilable(Tap)).void }
    def self.require_trusted_cask!(token, path, tap: nil)
      return if Homebrew::EnvConfig.no_require_tap_trust?

      tap = tap_from_path(path) || tap
      return unless tap
      return if trusted_tap?(tap)

      full_name = "#{tap.name}/#{::Utils.name_from_full_name(token)}"
      return if trusted?(:cask, full_name)

      raise_untrusted!(:cask, full_name, tap)
    end

    sig { params(path: Pathname, command: T.nilable(String)).void }
    def self.require_trusted_command!(path, command = nil)
      return if Homebrew::EnvConfig.no_require_tap_trust?
      return unless (tap = tap_from_path(path))
      return if trusted_tap?(tap)

      command_name = command || path.basename(path.extname).to_s.delete_prefix("brew-")
      full_name = "#{tap.name}/#{command_name}"
      return if trusted?(:command, full_name)

      raise_untrusted!(:command, full_name, tap)
    end

    sig { params(path: Pathname).returns(T::Boolean) }
    def self.trusted_formula_file?(path)
      trusted_file?(:formula, path)
    end

    sig { params(path: Pathname).returns(T::Boolean) }
    def self.trusted_cask_file?(path)
      trusted_file?(:cask, path)
    end

    sig { params(files: T::Array[Pathname]).returns(T::Array[Pathname]) }
    def self.trusted_formula_files(files)
      trusted_files(:formula, files)
    end

    sig { params(files: T::Array[Pathname]).returns(T::Array[Pathname]) }
    def self.trusted_cask_files(files)
      trusted_files(:cask, files)
    end

    sig { params(files: T::Array[Pathname]).returns(T::Array[Pathname]) }
    def self.trusted_command_files(files)
      trusted_files(:command, files)
    end

    sig { params(type: Symbol, path: Pathname).returns(T::Boolean) }
    def self.trusted_file?(type, path)
      return true if Homebrew::EnvConfig.no_require_tap_trust?
      return true unless (tap = tap_from_path(path))
      return true if trusted_tap?(tap)

      name = path.basename(path.extname).to_s
      name = name.delete_prefix("brew-") if type == :command
      full_name = "#{tap.name}/#{name}"
      return true if trusted?(type, full_name)
      return true if explicitly_allowed?(type, full_name, tap)

      false
    end
    private_class_method :trusted_file?

    sig { params(type: Symbol, files: T::Array[Pathname]).returns(T::Array[Pathname]) }
    def self.trusted_files(type, files)
      trusted_files = files.select { |file| trusted_file?(type, file) }
      # Keep in sync with the `HOMEBREW_COMPLETION` check in `homebrew-trusted-items` in `items.sh`.
      return trusted_files if ENV["HOMEBREW_COMPLETION"].present?

      skipped_taps = (files - trusted_files).filter_map { |file| tap_from_path(file) }.uniq.sort_by(&:name)
      skipped_taps.each do |tap|
        next if partially_trusted_tap?(tap)

        opoo "Skipping #{tap.name} because it is not trusted. Run `brew trust #{tap.name}` to trust it."
      end

      trusted_files
    end
    private_class_method :trusted_files
  end
end
