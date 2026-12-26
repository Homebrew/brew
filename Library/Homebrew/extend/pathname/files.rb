# typed: strict
# frozen_string_literal: true

class Pathname
  # Only appends to a file that is already created.
  #
  # @api public
  sig { params(content: String, open_args: T.anything).void }
  def append_lines(content, **open_args)
    raise "Cannot append file that doesn't exist: #{self}" unless exist?

    File.open(self, "a", **open_args) { |f| f.puts(content) }
  end

  # Write to a file atomically.
  #
  # NOTE: This always overwrites.
  #
  # @api public
  sig { params(content: String).void }
  def atomic_write(content)
    require "extend/file/atomic"

    old_stat = stat if exist?
    File.atomic_write(self) do |file|
      file.write(content)
    end

    return unless old_stat

    # Try to restore original file's permissions separately
    # atomic_write does it itself, but it actually erases
    # them if chown fails
    begin
      # Set correct permissions on new file
      chown(old_stat.uid, nil)
      chown(nil, old_stat.gid)
    rescue Errno::EPERM, Errno::EACCES
      # Changing file ownership failed, moving on.
      nil
    end

    begin
      # This operation will affect filesystem ACL's
      chmod(old_stat.mode)
    rescue Errno::EPERM, Errno::EACCES
      # Changing file permissions failed, moving on.
      nil
    end
  end

  sig {
    params(pattern: T.any(Pathname, String, Regexp), replacement: T.any(Pathname, String),
           block: T.nilable(T.proc.params(src: Pathname, dst: Pathname).returns(Pathname))).void
  }
  def cp_path_sub(pattern, replacement, &block)
    Utils::Output.odeprecated "Pathname#cp_path_sub", "Utils::Path.cp_path_sub"
    Utils::Path.cp_path_sub(self, pattern, replacement, &block)
  end

  sig { returns(T::Boolean) }
  def rmdir_if_possible
    Utils::Output.odeprecated "Pathname#rmdir_if_possible", "Utils::Path.rmdir_if_possible"
    Utils::Path.rmdir_if_possible(self)
  end

  sig { returns(String) }
  def sha256
    require "digest/sha2"
    # In integration tests only, raise when an unchanged file is rehashed
    # without the digest cache being involved.
    ::Downloadable::VerificationCache.check_repeated_hashing(self) if defined?(::Downloadable::VerificationCache)
    Digest::SHA256.file(self).hexdigest
  end

  sig { params(expected: T.nilable(Checksum)).void }
  def verify_checksum(expected)
    raise ChecksumMissingError if expected.blank?

    actual = Checksum.new(sha256.downcase)
    raise ChecksumMismatchError.new(self, expected, actual) if expected != actual
  end

  alias to_str to_s

  sig { params(src: Pathname).void }
  def make_relative_symlink(src)
    dirname.mkpath
    File.symlink(Utils::Path.relative_path_from(src, dirname), self)
  end

  sig { params(block: T.proc.void).void }
  def ensure_writable(&block)
    Utils::Output.odeprecated "Pathname#ensure_writable", "Utils::Path.ensure_writable"
    Utils::Path.ensure_writable(self, &block)
  end
end
