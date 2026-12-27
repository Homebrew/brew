# typed: strict
# frozen_string_literal: true

module Homebrew
  module API
    module Formula
      sig {
        params(
          formula:        ::Formula,
          path:           String,
          checksum:       T.nilable(Checksum),
          download_queue: DownloadQueueType,
          enqueue:        T::Boolean,
        ).returns(Homebrew::API::SourceDownload)
      }
      def self.source_download_path(formula, path, checksum: nil, download_queue: nil, enqueue: false)
        if checksum.nil? && (sha256 = formula.local_patch_checksums[path])
          checksum = Checksum.new(sha256)
        end
        if checksum.blank?
          raise CannotInstallFormulaError,
                "#{formula.full_name}: no checksum in API metadata for #{path}.\n" \
                "Run `brew update` to refresh the API metadata and try again."
        end

        download = Homebrew::API::SourceDownload.for_path(
          tap: formula.tap&.full_name || "Homebrew/homebrew-core", git_head: formula.tap_git_head || "HEAD",
          path:, checksum:, formula:
        )

        if enqueue
          require "download_queue"
          download_queue ||= Homebrew::DownloadQueue.default
          download_queue.enqueue(download)
        else
          download.fetch_verified
        end

        download
      end

      sig {
        params(
          formula:        ::Formula,
          download_queue: DownloadQueueType,
          enqueue:        T::Boolean,
        ).returns(Homebrew::API::SourceDownload)
      }
      def self.source_download(formula, download_queue: nil, enqueue: false)
        path = formula.ruby_source_path || "Formula/#{formula.name}.rb"
        source_download_path(formula, path, checksum: formula.ruby_source_checksum, download_queue:, enqueue:)
      end

      sig { params(formula: ::Formula).returns(::Formula) }
      def self.source_download_formula(formula)
        download = source_download(formula)

        unless download.symlink_location.exist?
          raise CannotInstallFormulaError,
                "#{formula.full_name} source code not found at #{download.symlink_location}. " \
                "Try `rm -rf $(brew --cache)/api-source` and retrying."
        end

        source_formula = Formulary.from_path(download.symlink_location,
                                             formula.active_spec_sym,
                                             alias_path: formula.alias_path,
                                             flags:      formula.class.build_flags)

        source_formula.resources.each do |resource|
          resource.patches.grep(LocalPatch) do |patch|
            source_download_path(formula, patch.file.to_s)
          end
        end
        source_formula.patchlist.grep(LocalPatch) do |patch|
          source_download_path(formula, patch.file.to_s)
        end

        source_formula
      end
    end
  end
end
