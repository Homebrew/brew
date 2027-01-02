# typed: strict
# frozen_string_literal: true

class Keg
  sig { returns(String) }
  def recursive_fgrep_args
    # for GNU grep; overridden for BSD grep on OS X
    "-lr"
  end

  # The regular files the keg-relative paths recorded in bottle metadata refer
  # to. Metadata may come from a mirror, so paths that would escape the keg
  # (absolute, via `..` or through a symlinked parent) are ignored rather than
  # followed.
  sig { params(relative_paths: T::Array[Pathname]).returns(T::Array[Pathname]) }
  def keg_files(relative_paths)
    keg_realpath = path.realpath
    relative_paths.filter_map do |relative_path|
      file = (path/relative_path).cleanpath
      next unless file.to_s.start_with?("#{path}/")
      next if file.symlink? || !file.file?
      next unless file.realpath.to_s.start_with?("#{keg_realpath}/")

      file
    end
  end

  # Files containing the string, grouped by inode so that hardlinks to the
  # same file appear together.
  sig { params(string: T.any(String, Pathname)).returns(T::Array[T::Array[Pathname]]) }
  def files_matching_by_inode(string)
    files = T.let([], T::Array[Pathname])
    Utils.popen_read({ "LC_ALL" => "C" }, "fgrep", recursive_fgrep_args, string, to_s) do |io|
      until io.eof?
        file = Pathname.new(io.readline.chomp)
        # Don't return symbolic links.
        files << file unless file.symlink?
      end
    end
    files.group_by { |file| file.stat.ino }.values
  end

  sig {
    params(string: T.any(String, Pathname), include_movabs: T::Boolean,
           block: T.proc.params(arg0: Pathname).void).void
  }
  def each_unique_file_matching(string, include_movabs: false, &block)
    # Hardlinks share an inode with the file they point to, so only the first
    # name of each inode is yielded.
    groups = include_movabs ? relocation_inode_groups(string.to_s, nil) : files_matching_by_inode(string)
    groups.each { |group| yield group.fetch(0) }
  end

  # 4096 bytes is a conservative default matching the memory page/disk
  # block size of most architectures.
  READ_MAX_BYTES = 4096
  private_constant :READ_MAX_BYTES

  sig { params(file: Pathname).returns(T::Boolean) }
  def binary_file?(file)
    file.open("rb") do |f|
      while (chunk = f.read(READ_MAX_BYTES))
        return true if chunk.include?(NULL_BYTE)
      end
      false
    end
  rescue Errno::ENOENT, Errno::EACCES, Errno::EISDIR
    false
  end

  sig { returns(Pathname) }
  def lib
    path/"lib"
  end

  sig { returns(Pathname) }
  def libexec
    path/"libexec"
  end

  sig { returns(T::Array[Pathname]) }
  def libtool_files
    libtool_files = []

    path.find do |pn|
      next if pn.symlink? || pn.directory? || Keg::LIBTOOL_EXTENSIONS.exclude?(pn.extname)

      libtool_files << pn
    end
    libtool_files
  end

  sig { returns(T::Array[Pathname]) }
  def symlink_files
    symlink_files = []
    path.find do |pn|
      symlink_files << pn if pn.symlink?
    end

    symlink_files
  end

  # Yields each printable string in the file with its hexadecimal offset, as
  # `strings -t x` reports them. ELF files yield only the strings the loader
  # or the program can reach, see `elf_relocation_strings`.
  sig { params(file: Pathname, string: String, block: T.proc.params(candidate: [String, String]).void).void }
  def self.each_candidate_string(file, string, &block)
    if (elf_strings = elf_relocation_strings(file, string))
      elf_strings.each(&block)
      return
    end

    Utils.popen_read("strings", args: [*strings_encoding_args, "-t", "x", "-", file.to_s]) do |io|
      until io.eof?
        line = io.readline.chomp
        offset, match = line.split(" ", 2)
        odie "Failed to parse strings output: #{line.inspect}" if offset.nil? || match.nil?

        yield [offset, match]
      end
    end
  end

  private

  # PHAR executables can lack an extension. The signature trailer covers
  # the PHP stub and archive, including any literal default search paths.
  sig { params(contents: String).returns(T::Boolean) }
  def signed_phar?(contents)
    contents.end_with?("GBMB") && contents.match?(/__halt_compiler\s*\(\s*\)\s*;/in)
  end
end
