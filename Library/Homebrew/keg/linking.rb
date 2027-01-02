# typed: strict
# frozen_string_literal: true

class Keg
  sig { returns(T::Boolean) }
  def linked?
    linked_keg_record.symlink? &&
      linked_keg_record.directory? &&
      path == resolved_path(linked_keg_record)
  end

  sig { returns(T::Boolean) }
  def optlinked?
    opt_record.symlink? && path == resolved_path(opt_record)
  end

  sig { returns(T::Array[Pathname]) }
  def oldname_opt_records
    return @oldname_opt_records unless @oldname_opt_records.empty?

    @oldname_opt_records = if (opt_dir = HOMEBREW_PREFIX/"opt").directory?
      opt_dir.subdirs.select do |dir|
        dir.symlink? && dir != opt_record && path.parent == resolved_path(dir).parent
      end
    else
      []
    end
  end

  sig { params(verbose: T::Boolean, dry_run: T::Boolean, overwrite: T::Boolean).void }
  def optlink(verbose: false, dry_run: false, overwrite: false)
    remove_old_aliases
    opt_record.delete if opt_record.symlink? || opt_record.exist?
    make_relative_symlink(opt_record, path, verbose:, dry_run:, overwrite:)
    aliases.each do |a|
      alias_opt_record = opt_record.parent/a
      alias_opt_record.delete if alias_opt_record.symlink? || alias_opt_record.exist?
      make_relative_symlink(alias_opt_record, path, verbose:, dry_run:, overwrite:)
    end

    oldname_opt_records.each do |record|
      record.delete
      make_relative_symlink(record, path, verbose:, dry_run:, overwrite:)
    end
  end

  protected

  sig { params(src: Pathname, dst: Pathname, relative_src: Pathname).returns(T::Boolean) }
  def skip_link?(src, dst, relative_src)
    return true if File.basename(src) == ".DS_Store"

    resolved_src = resolved_path(src)
    return true if resolved_src == dst
    # Skip symlinks where the source is located in another keg at the same
    # relative path. Split formulae (e.g. llvm + flang) can use these when
    # their binaries need to find files at a specific relative path.
    return true if resolved_src.fnmatch?("#{HOMEBREW_PREFIX}/opt/*/#{relative_src}", File::FNM_PATHNAME)

    # Don't link pyc or pyo files because Python overwrites these
    # cached object files and next time brew wants to link, the
    # file is in the way.
    PYC_EXTENSIONS.include?(src.extname) && src.to_s.include?("/site-packages/")
  end

  # symlinks the contents of path+relative_dir recursively into #{HOMEBREW_PREFIX}/relative_dir
  sig {
    params(
      relative_dir: T.any(String, Pathname),
      verbose:      T::Boolean,
      dry_run:      T::Boolean,
      overwrite:    T::Boolean,
      _block:       T.proc.params(relative_path: Pathname).returns(T.nilable(Symbol)),
    ).void
  }
  def link_dir(relative_dir, verbose: false, dry_run: false, overwrite: false, &_block)
    root = path/relative_dir
    return unless root.exist?

    root.find do |src|
      next if src == root

      relative_src = relative_path_from(src, path)
      dst = HOMEBREW_PREFIX + relative_src
      dst.extend ObserverPathnameExtension

      if (file = src.symlink? || src.file?)
        Find.prune if skip_link?(src, dst, relative_src)

        action = yield relative_path_from(src, root)
        Find.prune if [nil, :skip_file].include?(action)
        next if action == :info && File.basename(src) == "dir" # skip historical local 'dir' files
      else
        next unless link_or_prune_directory?(src, dst)

        action = yield relative_path_from(src, root)
        next if skip_directory_link?(dst, action, verbose:, dry_run:, overwrite:)
      end

      make_relative_symlink(dst, src, verbose:, dry_run:, overwrite:)
      Find.prune unless file
      install_info(dst, dry_run:) if action == :info
    end
  end

  private

  sig {
    params(dst: Pathname, action: T.nilable(Symbol), verbose: T::Boolean, dry_run: T::Boolean,
           overwrite: T::Boolean)
      .returns(T::Boolean)
  }
  def skip_directory_link?(dst, action, verbose:, dry_run:, overwrite:)
    Find.prune if action == :skip_dir
    return true if resolve_any_conflicts(dst, verbose:, dry_run:, overwrite:)
    return false if action != :mkpath

    dst.mkpath unless dry_run
    true
  end

  sig { params(dst: Pathname, dry_run: T::Boolean).void }
  def install_info(dst, dry_run:)
    Utils::Path.install_info(dst, verbose: ObserverPathnameExtension.verbose?) unless dry_run
  end

  sig { params(src: Pathname, dst: Pathname).returns(T::Boolean) }
  def link_or_prune_directory?(src, dst)
    # Keep walking the tree if the destination is already a real directory.
    return false if !src.directory? || (dst.directory? && !dst.symlink?)

    # no need to put .app bundles in the path, the user can just use
    # spotlight, or the open command and actual mac apps use an equivalent
    Find.prune if src.extname == ".app"
    true
  end
end
