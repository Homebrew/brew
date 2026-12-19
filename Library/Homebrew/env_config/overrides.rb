# typed: strict
# frozen_string_literal: true

module Homebrew
  module EnvConfig
    module_function

    sig { returns(T::Boolean) }
    def bottle_domain_custom?
      Homebrew::EnvConfig.bottle_domain != HOMEBREW_BOTTLE_DEFAULT_DOMAIN
    end

    sig { returns(String) }
    def make_jobs
      jobs = ENV["HOMEBREW_MAKE_JOBS"].to_i
      return jobs.to_s if jobs.positive?

      ENVS.fetch(:HOMEBREW_MAKE_JOBS)
          .fetch(:default)
          .call
          .to_s
    end

    sig { returns(T::Array[String]) }
    def cask_opts
      Shellwords.shellsplit(ENV.fetch("HOMEBREW_CASK_OPTS", ""))
    rescue ArgumentError => e
      odie "HOMEBREW_CASK_OPTS is not valid shell syntax: #{e.message}"
    end

    sig { returns(T::Boolean) }
    def self.cask_opts_binaries?
      cask_opts.reverse_each do |opt|
        return true if opt == "--binaries"
        return false if opt == "--no-binaries"
      end

      method_name = :cask_opts_binaries
      env_value = T.cast(Homebrew::EnvConfig.public_send(method_name), T.nilable(String))
      return FALSY_VALUES.exclude?(env_value.downcase) if env_value.present?

      true
    end

    sig { returns(T::Boolean) }
    def cask_opts_require_sha?
      return true if cask_opts.include?("--require-sha")

      method_name = :cask_opts_require_sha
      env_value = T.cast(Homebrew::EnvConfig.public_send(method_name), T.nilable(String))
      env_value.present? && FALSY_VALUES.exclude?(env_value.downcase)
    end

    sig { returns(T::Boolean) }
    def forbid_packages_from_paths?
      true
    end

    sig { returns(T::Boolean) }
    def verify_attestations?
      return false if EnvConfig.no_verify_attestations?

      ENV["HOMEBREW_VERIFY_ATTESTATIONS"].present? || EnvConfig.developer?
    end

    sig { returns(T::Boolean) }
    def automatically_set_no_install_from_api?
      ENV["HOMEBREW_AUTOMATICALLY_SET_NO_INSTALL_FROM_API"].present?
    end

    sig { returns(T::Boolean) }
    def devcmdrun?
      Homebrew::Settings.read("devcmdrun") == "true"
    end

    sig { returns(Integer) }
    def download_concurrency
      concurrency = ENV.fetch("HOMEBREW_DOWNLOAD_CONCURRENCY", "auto")
      concurrency = if concurrency == "auto"
        require "os"
        require "hardware"
        Hardware::CPU.cores * 2
      else
        concurrency.to_i
      end

      [concurrency, 1].max
    end
  end
end
