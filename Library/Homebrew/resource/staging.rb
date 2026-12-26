# typed: strict
# frozen_string_literal: true

class Resource
  # Verifies download and unpacks it.
  # The block may call `|resource, staging| staging.retain!` to retain the staging
  # directory. Subclasses that override stage should implement the tmp
  # dir using {Mktemp} so that works with all subtypes.
  #
  # @api public
  sig {
    params(
      target:        T.nilable(T.any(String, Pathname)),
      debug_symbols: T::Boolean,
      staging_path:  T.nilable(Pathname),
      staged:        T::Boolean,
      block:         T.nilable(T.proc.params(arg0: ResourceStageContext).void),
    ).void
  }
  def stage(target = nil, debug_symbols: false, staging_path: nil, staged: false, &block)
    raise ArgumentError, "Target directory or block is required" if !target && !block_given?

    prepare_patches
    fetch_patches(skip_downloaded: true)
    begin
      if !downloaded?
        fetch
      elsif !staged
        verify_download_integrity(cached_download)
      end
    rescue ChecksumMismatchError
      # Remove the known-bad download so the next attempt fetches it again.
      clear_cache
      raise
    end

    unpack(target, debug_symbols:, staging_path:, staged:, &block)
  end

  sig { void }
  def prepare_patches
    patches.grep(DATAPatch) do |patch|
      spec = T.cast(owner, SoftwareSpec)
      patch.path = T.cast(spec.owner, ::Formula).path
    end
  end

  sig { params(skip_downloaded: T::Boolean).void }
  def fetch_patches(skip_downloaded: false)
    external_patches = patches.grep(ExternalPatch)
    external_patches.reject!(&:downloaded?) if skip_downloaded
    external_patches.each(&:fetch)
  end

  sig { void }
  def apply_patches
    return if patches.empty?

    ohai "Patching #{name}"
    patches.each(&:apply)
  end

  # If a target is given, unpack there; else unpack to a temp folder.
  # If block is given, yield to that block with `|stage|`, where stage
  # is a {ResourceStageContext}.
  # A target or a block must be given, but not both.
  # With `staging_path`, unpack into that directory rather than a fresh
  # temporary one and, with `staged` too, reuse its already unpacked and
  # patched contents.
  sig {
    params(
      target:        T.nilable(T.any(String, Pathname)),
      debug_symbols: T::Boolean,
      staging_path:  T.nilable(Pathname),
      staged:        T::Boolean,
      block:         T.nilable(T.proc.params(arg0: ResourceStageContext).void),
    ).void
  }
  def unpack(target = nil, debug_symbols: false, staging_path: nil, staged: false, &block)
    target = Pathname.pwd/target if target
    # A formula's `fetch` adds files to the shared staging directory, so
    # record the unpacked source's modification time for the build phase.
    source_modified_time_path = (staging_path/".source_modified_time" if staging_path)
    stage_resource(download_name, debug_symbols:, staging_path:) do |staging|
      stage_unpacked = proc do
        source_modified_time = if staged && source_modified_time_path&.exist?
          Time.at(source_modified_time_path.read.to_i)
        else
          downloader.source_modified_time
        end
        if source_modified_time_path && !staged
          source_modified_time_path.write(source_modified_time.to_i.to_s)
          # Don't dirty the git tree for git clones, which some builds embed in their version.
          git_dir = staging_path/".git"
          if git_dir.directory? && !git_dir.symlink?
            (git_dir/"info").mkpath
            (git_dir/"info/exclude").open("a") { |file| file.puts source_modified_time_path.basename }
          end
        end
        @source_modified_time = source_modified_time.freeze
        apply_patches unless staged
        if block
          yield(ResourceStageContext.new(self, staging))
        elsif target
          target.install Pathname.pwd.children
        end
      end

      next downloader.chdir(&stage_unpacked) if staged

      downloader.stage(&stage_unpacked)
    end
  end

  protected

  sig {
    type_parameters(:U)
      .params(
        prefix:        String,
        debug_symbols: T::Boolean,
        staging_path:  T.nilable(Pathname),
        block:         T.proc.params(arg0: Mktemp).returns(T.type_parameter(:U)),
      ).returns(T.type_parameter(:U))
  }
  def stage_resource(prefix, debug_symbols: false, staging_path: nil, &block)
    Mktemp.new(prefix, retain_in_cache: debug_symbols, path: staging_path).run(&block)
  end
end
