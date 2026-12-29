# typed: strict
# frozen_string_literal: true

module Homebrew
  module Attestation
    module Verifier
      # JSON 2.18.3 backported the duplicate-key fix for CVE-2026-33210 from 2.19.2.
      # ruby_check_version_script.rb also loads this file before Sorbet is available.
      sig { returns(T::Boolean) } if defined?(T)
      def self.supported_json?
        version = Gem::Version.new(JSON::VERSION)
        version >= Gem::Version.new("2.19.2") || Gem::Requirement.new("~> 2.18.3").satisfied_by?(version)
      end
    end
  end
end
