# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    sig { void }
    def self.write_names_and_aliases
      Homebrew::API::Internal.write_formula_names_and_aliases
      Homebrew::API::Internal.write_cask_names
    end

    sig { params(type: String, regenerate: T::Boolean, names: T.proc.returns(T::Array[String])).returns(T::Boolean) }
    def self.write_names_file!(type, regenerate:, &names)
      names_path = HOMEBREW_CACHE_API/"#{type}_names.txt"
      if !names_path.exist? || regenerate
        names_path.unlink if names_path.exist?
        names_path.write(yield.sort.join("\n"))
        return true
      end

      false
    end

    sig {
      params(type: String, regenerate: T::Boolean,
             aliases: T.proc.returns(T::Hash[String, String])).returns(T::Boolean)
    }
    def self.write_aliases_file!(type, regenerate:, &aliases)
      aliases_path = HOMEBREW_CACHE_API/"#{type}_aliases.txt"
      if !aliases_path.exist? || regenerate
        aliases_text = yield.map do |alias_name, real_name|
          "#{alias_name}|#{real_name}"
        end
        aliases_path.unlink if aliases_path.exist?
        aliases_path.write(aliases_text.sort.join("\n"))
        return true
      end

      false
    end

    sig {
      params(
        regenerate: T::Boolean,
        source:     Pathname,
        formulae:   T.proc.returns(T::Hash[String, T::Hash[String, T.untyped]]),
      ).returns(T::Boolean)
    }
    def self.write_executables_file!(regenerate:, source:, &formulae)
      executables_path = HOMEBREW_CACHE_API/"internal/executables.txt"
      # The file is derived only from the API data in `source`, so it stays
      # current until that file next changes or is revalidated.
      executables_mtime, source_mtime = [executables_path, source].map do |path|
        path.mtime
      rescue Errno::ENOENT
        nil
      end
      return false if !regenerate && executables_mtime && source_mtime && source_mtime <= executables_mtime

      executables_lines = yield.filter_map do |name, hash|
        executables = T.cast(hash["executables"], T.nilable(T::Array[String]))
        next if executables.blank?

        "#{name}:#{executables.join(" ")}"
      end
      if executables_lines.empty?
        begin
          executables_path.unlink
          return true
        rescue Errno::ENOENT
          return false
        end
      end

      executables_path.dirname.mkpath
      executables_path.write("#{executables_lines.sort.join("\n")}\n")
      true
    rescue Errno::EACCES, Errno::EPERM
      # Sandboxed workers load formulae but cannot write to the cache.
      false
    end

    sig { params(target: Pathname).returns(T::Boolean) }
    def self.download_executables_file_from_github_packages!(target)
      require "utils/curl"

      github_packages_url = "https://ghcr.io/v2/homebrew/core/command-not-found/executables"
      manifest_args = [
        "--fail", "--location",
        "--header", "Accept: application/vnd.oci.image.manifest.v1+json",
        "#{github_packages_url}/manifests/latest"
      ]
      if HOMEBREW_GITHUB_PACKAGES_AUTH.present?
        manifest_args.insert(-2, "--header", "Authorization: #{HOMEBREW_GITHUB_PACKAGES_AUTH}")
      end

      manifest_output = Utils::Curl.curl_output(*manifest_args, show_error: false)
      return false unless manifest_output.success?

      manifest = JSON.parse(manifest_output.stdout)
      layers = T.cast(manifest.fetch("layers"), T::Array[T::Hash[String, T.untyped]])
      layer = layers.find do |candidate|
        candidate.dig("annotations", "org.opencontainers.image.title") == target.basename.to_s
      end
      return false if layer.nil?

      digest = T.cast(layer["digest"], T.nilable(String))
      return false if digest.blank?

      download_args = ["--fail"]
      if HOMEBREW_GITHUB_PACKAGES_AUTH.present?
        download_args += ["--header", "Authorization: #{HOMEBREW_GITHUB_PACKAGES_AUTH}"]
      end
      download_args << "#{github_packages_url}/blobs/#{digest}"
      target.dirname.mkpath
      Utils::Curl.curl_download(*download_args, to: target, show_error: false)
      FileUtils.touch(target)
      true
    rescue ErrorDuringExecution, JSON::ParserError, KeyError, TypeError
      target.unlink if target.exist? && target.empty?

      false
    end
  end
end
