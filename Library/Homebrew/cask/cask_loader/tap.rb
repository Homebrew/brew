# typed: strict
# frozen_string_literal: true

module Cask
  module CaskLoader
    # @api private
    # Load a registered tap source file for auditing or CI.
    T::Sig::WithoutRuntime.sig { params(path: T.any(String, Pathname)).returns(Cask) }
    def self.from_tap_path(path)
      tap_path = ::Utils::Path.tap_package_path(Pathname(path), :cask)
      raise CaskUnavailableError.new(path.to_s, "Not a registered tap source file.") unless tap_path

      from_path(tap_path)
    end

    sig {
      params(tapped_token: String, warn: T::Boolean, migrated_from: T::Array[String])
        .returns(T.nilable([String, Tap, T.nilable(Symbol)]))
    }
    def self.tap_cask_token_type(tapped_token, warn:, migrated_from: [])
      return unless (tap_with_token = Tap.with_cask_token(tapped_token))

      tap, token = tap_with_token

      type = nil

      if (new_token = tap.cask_renames[token].presence)
        old_token = tap.core_cask_tap? ? token : tapped_token
        token = new_token
        new_token = tap.core_cask_tap? ? token : "#{tap}/#{token}"
        type = :rename
      elsif (new_tap_name = tap.tap_migrations[token].presence)
        new_tap, new_token = Tap.with_cask_token(new_tap_name)
        unless new_tap
          if new_tap_name.include?("/")
            new_tap = Tap.fetch(new_tap_name)
            new_token = token
          else
            new_tap = tap
            new_token = new_tap_name
          end
        end
        new_tapped_token = "#{new_tap}/#{new_token}"

        if tapped_token != new_tapped_token
          return if migrated_from.include?(new_tapped_token)

          old_token = tap.core_cask_tap? ? token : tapped_token
          token_tap_type = tap_cask_token_type(
            new_tapped_token, warn: false, migrated_from: [*migrated_from, tapped_token]
          )
          return unless token_tap_type

          token, tap, = token_tap_type
          new_token = new_tap.core_cask_tap? ? token : "#{tap}/#{token}"
          type = :migration
        end
      end

      if warn && old_token && new_token
        destination_exists = find_cask_in_tap(token, tap).exist? ||
                             (tap.core_cask_tap? && CoreCaskTap.instance.use_api? &&
                              Homebrew::API.cask_token?(token))
        opoo "Cask #{old_token} was renamed to #{new_token}." if destination_exists
      end

      [token, tap, type]
    end

    sig { params(token: T.any(String, Symbol)).returns(Pathname) }
    def self.default_path(token)
      find_cask_in_tap(token.to_s.downcase, CoreCaskTap.instance)
    end

    sig { params(token: String, tap: Tap).returns(Pathname) }
    def self.find_cask_in_tap(token, tap)
      filename = "#{token}.rb"

      # With the API the sharded path can be computed directly, avoiding
      # building a map of ~8000 `Pathname`s for a single lookup.
      if tap.is_a?(CoreCaskTap) && tap.use_api?
        return tap.new_cask_path(token) if Homebrew::API.cask_token?(token)

        return tap.cask_dir/filename
      end

      tap.cask_files_by_name.fetch(token, tap.cask_dir/filename)
    end
  end
end
