# typed: strict
# frozen_string_literal: true

class Keg
  private

  sig {
    params(
      dst:       Pathname,
      dry_run:   T::Boolean,
      verbose:   T::Boolean,
      overwrite: T::Boolean,
    ).returns(T.nilable(TrueClass))
  }
  def resolve_any_conflicts(dst, dry_run: false, verbose: false, overwrite: false)
    return unless dst.symlink?

    src = resolved_path(dst)

    # `src` itself may be a symlink, so check lstat to ensure we are dealing with
    # a directory and not a symlink pointing to a directory (which needs to be
    # treated as a file). In other words, we only want to resolve one symlink.

    begin
      stat = src.lstat
    rescue Errno::ENOENT
      # dst is a broken symlink, so remove it.
      dst.unlink unless dry_run
      return
    end

    return unless stat.directory?

    begin
      keg = Keg.for(src)
    rescue NotAKegError
      puts "Won't resolve conflicts for symlink #{dst} as it doesn't resolve into the Cellar." if verbose
      return
    end

    # A dry run leaves the other keg's directory symlink in place, so relinking
    # that keg here would write through the symlink into its own files.
    return true if dry_run

    dst.unlink
    keg.link_dir(src, dry_run: false, verbose: false, overwrite: false) { :mkpath }
    true
  end

  sig { params(dst: Pathname, src: Pathname, verbose: T::Boolean, dry_run: T::Boolean, overwrite: T::Boolean).void }
  def make_relative_symlink(dst, src, verbose: false, dry_run: false, overwrite: false)
    if dst.symlink? && src == resolved_path(dst)
      puts "Skipping; link already exists: #{dst}" if verbose
      return
    end

    # cf. git-clean -n: list files to delete, don't really link or delete
    if dry_run && overwrite
      print_dry_run_removal(dst)
      return
    end

    # list all link targets
    if dry_run
      puts dst
      return
    end

    if overwrite && (dst.exist? || dst.symlink?)
      record_cask_symlink(dst)
      dst.delete
    end
    dst.make_relative_symlink(src)
  rescue Errno::EEXIST => e
    raise ConflictError.new(self, src.relative_path_from(path), dst, e) if dst.exist? && record_cask_symlink(dst).nil?

    if dst.symlink?
      dst.unlink
      retry
    end

    raise LinkError.new(self, src.relative_path_from(path), dst, e)
  rescue Errno::EACCES => e
    raise DirectoryNotWritableError.new(self, src.relative_path_from(path), dst, e)
  rescue SystemCallError => e
    raise LinkError.new(self, src.relative_path_from(path), dst, e)
  end

  sig { params(dst: Pathname).void }
  def print_dry_run_removal(dst)
    if dst.symlink?
      puts "#{dst} -> #{resolved_path(dst)}"
    elsif dst.exist?
      puts dst
    end
  end

  sig { params(alias_symlink: Pathname, alias_match_path: Pathname, match_parent: T::Boolean).void }
  def remove_alias_symlink(alias_symlink, alias_match_path, match_parent: false)
    if alias_symlink.symlink? && alias_symlink.exist?
      alias_path = alias_symlink.realpath
      alias_path = alias_path.parent if match_parent
      alias_symlink.delete if alias_match_path.exist? && alias_path == alias_match_path.realpath
    elsif alias_symlink.symlink? || alias_symlink.exist?
      alias_symlink.delete
    end
  end

  # Casks skip linking over formula symlinks (`Cask::Artifact::Symlinked#conflicting_formula`) and
  # formulae overwrite cask symlinks, so record `dst` for the trailing warning and rollback if it is one,
  # returning the cask's token.
  sig { params(dst: Pathname).returns(T.nilable(String)) }
  def record_cask_symlink(dst)
    return unless dst.symlink?

    @cask_symlink_tokens ||= begin
      require "cask/caskroom"
      Cask::Caskroom.casks.each_with_object({}) do |cask, tokens|
        cask.artifacts.each do |artifact|
          next unless artifact.is_a?(Cask::Artifact::Symlinked)

          tokens[artifact.target] = cask.token if artifact.target_links_to_source?
        end
      end
    end
    cask_token = @cask_symlink_tokens[dst]
    @overwritten_cask_symlinks[dst] = [cask_token, dst.readlink] if cask_token
    cask_token
  end
end
