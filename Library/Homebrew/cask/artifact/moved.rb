# typed: strict
# frozen_string_literal: true

require "cask/artifact/relocated"
require "cask/quarantine"

module Cask
  module Artifact
    # Superclass for all artifacts that are installed by moving them to the target location.
    class Moved < Relocated
      sig { returns(String) }
      def self.english_description
        "#{english_name}s"
      end

      # Whether installation adopted an existing target.
      sig { returns(T::Boolean) }
      def adopted? = @adopted == true

      sig { returns(String) }
      def summarize_installed
        if target.exist?
          "#{printable_target} (#{target.abv})"
        else
          Formatter.error(printable_target, label: "Missing #{self.class.english_name}")
        end
      end

      sig { overridable.params(target: Pathname, source: Pathname).returns(T::Array[T.any(String, Pathname)]) }
      def backup_copy_args(target, source)
        # Preserve extended attributes and merge directory contents if cp retries with sudo.
        ["-pR", target.lstat.directory? ? "#{target}/." : target, source]
      end
    end

    require_relative "moved/installation"
    require_relative "moved/removal"
  end
end

require "extend/os/cask/artifact/moved"
