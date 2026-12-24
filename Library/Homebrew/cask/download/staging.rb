# typed: strict
# frozen_string_literal: true

module Cask
  class Download
    sig { returns(UnpackStrategy) }
    def primary_container
      return @primary_container if @primary_container

      downloaded_path = cask.download || fetch(quiet: true)
      primary_container = UnpackStrategy.detect(downloaded_path, type: cask.container&.type, merge_xattrs: true)
      @primary_container = T.let(primary_container, T.nilable(UnpackStrategy))
      primary_container
    end

    sig { params(to: Pathname, verbose: T::Boolean, container: T.nilable(UnpackStrategy)).void }
    def extract_primary_container(to:, verbose:, container: nil)
      odebug "Extracting primary container"

      container ||= primary_container
      raise "unexpected nil primary_container" unless container

      odebug "Using container class #{container.class} for #{container.path}"

      if (nested_container = cask.container&.nested)
        Dir.mktmpdir("cask-installer", HOMEBREW_TEMP) do |tmpdir|
          tmpdir = Pathname(tmpdir)
          container.extract(to: tmpdir, basename:, verbose:)

          FileUtils.chmod_R "+rw", tmpdir/nested_container, force: true, verbose: verbose

          UnpackStrategy.detect(tmpdir/nested_container, merge_xattrs: true)
                        .extract_nestedly(to:, verbose:)
        end
      elsif to == staged_path_from_download_queue
        container.extract_to_staging(to:, basename:, verbose:)
      else
        container.extract_nestedly(to:, basename:, verbose:)
      end

      Quarantine.propagate(from: container.path, to:)
    end

    sig { params(target_dir: Pathname).void }
    def process_rename_operations(target_dir:)
      return if cask.rename.empty?

      odebug "Processing rename operations in #{target_dir}"

      cask.rename.each do |rename_operation|
        odebug "Renaming #{rename_operation.from} to #{rename_operation.to}"
        rename_operation.perform_rename(target_dir)
      end
    end

    sig { override.returns(Pathname) }
    def staged_path_from_download_queue
      # Casks can use :no_check and each tap can rename files after extraction.
      source = Digest::SHA256.hexdigest([cask.tap, cask.sha256, download_key].join("\0"))
      HOMEBREW_TEMP_CASKROOM/source/cask.staged_path.relative_path_from(Caskroom.path)
    end

    sig { returns(Pathname) }
    def staged_path_from_download_queue_marker
      Pathname("#{staged_path_from_download_queue}.staged")
    end

    sig { params(command: T.class_of(SystemCommand)).void }
    def purge_staged_from_download_queue(command: SystemCommand)
      staged_marker = staged_path_from_download_queue_marker
      Utils.gain_permissions_remove(staged_marker, command:) if staged_marker.symlink? || staged_marker.exist?

      staged_path = staged_path_from_download_queue
      Utils.gain_permissions_remove(staged_path, command:) if staged_path.exist?

      ::Utils::Path.rmdir_if_possible(staged_path.parent)
      ::Utils::Path.rmdir_if_possible(staged_path.parent.parent)
    end

    sig { override.params(download: Pathname, pour: T::Boolean).returns(T::Boolean) }
    def stage_from_download_queue?(download, pour:)
      return false unless pour
      return false if cask.staged_path.exist? || staged_path_from_download_queue_marker.exist?

      UnpackStrategy.detect(download, type:         cask.container&.type,
                                      merge_xattrs: true).dependencies.all? do |dependency|
        case dependency
        when Formula
          dependency.any_version_installed? && dependency.optlinked?
        when Cask
          dependency.installed?
        end
      end
    end

    sig { override.params(download: Pathname, pour: T::Boolean).void }
    def stage_from_download_queue(download, pour:)
      return unless stage_from_download_queue?(download, pour:)

      purge_staged_from_download_queue
      cask.download ||= download
      extract_primary_container(
        to:        staged_path_from_download_queue,
        verbose:   false,
        container: UnpackStrategy.detect(
          download,
          type:         cask.container&.type,
          merge_xattrs: true,
        ),
      )
      process_rename_operations(target_dir: staged_path_from_download_queue)
      FileUtils.ln_s(staged_path_from_download_queue, staged_path_from_download_queue_marker)
    # Catch any exception type here to clean up partial queued extractions.
    rescue Exception # rubocop:disable Lint/RescueException
      ::Utils::Interrupts.ignore do
        purge_staged_from_download_queue
      end
      raise
    end
  end
end
