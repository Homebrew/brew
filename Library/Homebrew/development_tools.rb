# typed: strict
# frozen_string_literal: true

require "version"
require "simulate_system"
require "utils/output"
require "utils/popen"

# Helper class for gathering information about development tools.
#
# @api public
class DevelopmentTools
  extend Utils::Output::Mixin

  # Locate a development tool.
  #
  # @api public
  sig { params(tool: T.any(String, Symbol)).returns(T.nilable(Pathname)) }
  def self.locate(tool)
    # Don't call tools (cc, make, strip, etc.) directly!
    # Give the name of the binary you look for as a string to this method
    # in order to get the full path back as a Pathname.
    (@locate ||= T.let({}, T.nilable(T::Hash[T.any(String, Symbol), T.untyped]))).fetch(tool) do |key|
      @locate[key] = if File.executable?(path = "/usr/bin/#{tool}")
        Pathname.new path
      # Homebrew GCCs most frequently; much faster to check this before xcrun
      elsif (path = HOMEBREW_PREFIX/"bin/#{tool}").executable?
        path
      end
    end
  end

  sig { returns(T::Boolean) }
  def self.installed?
    !!(locate("clang") || locate("gcc"))
  end

  sig { returns(String) }
  def self.installation_instructions
    "Install Clang or run `brew install gcc`."
  end

  sig { returns(String) }
  def self.custom_installation_instructions
    installation_instructions
  end

  sig { params(resource: String).returns(String) }
  def self.insecure_download_warning(resource)
    package = curl_handles_most_https_certificates? ? "ca-certificates" : "curl"
    "Using `--insecure` with curl to download #{resource} because we need it to run " \
      "`brew install #{package}` in order to download securely from now on. " \
      "Checksums will still be verified."
  end

  sig { returns(T::Boolean) }
  def self.needs_build_formulae?
    needs_libc_formula? || needs_compiler_formula?
  end

  sig { returns(T::Boolean) }
  def self.needs_libc_formula?
    false
  end

  sig { returns(T::Boolean) }
  def self.needs_compiler_formula?
    false
  end

  sig { returns(T::Boolean) }
  def self.curl_handles_most_https_certificates?
    true
  end

  sig { returns(T::Boolean) }
  def self.ca_file_substitution_required?
    ENV["HOMEBREW_FORCE_BREWED_CA_CERTIFICATES"].present? &&
      !(HOMEBREW_PREFIX/"etc/ca-certificates/cert.pem").exist?
  end

  sig { returns(T::Boolean) }
  def self.curl_substitution_required?
    return false if curl_handles_most_https_certificates? || HOMEBREW_BREWED_CURL_PATH.exist?

    require "utils/curl"

    Utils::Curl.curl_version < Version.new(ENV.fetch("HOMEBREW_MINIMUM_CURL_VERSION"))
  end

  sig { returns(T::Hash[String, T.nilable(String)]) }
  def self.build_system_info
    {
      "os"         => HOMEBREW_SYSTEM,
      "os_version" => OS_VERSION,
      "cpu_family" => Hardware::CPU.family.to_s,
    }
  end
end

require_relative "development_tools/compilers"

require "extend/os/development_tools"
