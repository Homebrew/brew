# typed: strict
# frozen_string_literal: true

class Sandbox
  class Landlock
    sig { params(denied_paths: T::Array[::Pathname]).returns(T::Array[String]) }
    def readable_paths(denied_paths)
      return [] if denied_paths.empty? || denied_paths.include?(root_path)

      paths = profile_paths(allow: true, operation: "file-read").select { |path| File.exist?(path) }
      root_path.children.sort.each { |path| add_readable_path(path, denied_paths, paths) }
      paths.uniq
    rescue Errno::EACCES
      raise <<~EOS
        Cannot set up the Linux sandbox: permission denied when listing #{root_path}.
        Homebrew needs this listing to build its sandbox rules.
        If running inside another sandbox, allow directory listings of #{root_path}
        in its policy or run Homebrew outside it.
      EOS
    end

    private

    sig { returns(T::Array[::Pathname]) }
    def denied_read_paths
      profile_paths(allow: false, operation: "file-read").filter_map do |path|
        pathname = ::Pathname.new(path)
        pathname.lstat
        pathname
      rescue Errno::ENOENT
        nil
      end
    end

    sig { params(path: ::Pathname, denied_paths: T::Array[::Pathname], paths: T::Array[String]).void }
    def add_readable_path(path, denied_paths, paths)
      return if denied_paths.include?(path)

      path_stat = path.lstat
      return if path_stat.symlink?

      if path_stat.directory? && denied_paths.any? { |denied_path| denied_path.ascend.include?(path) }
        path.children.sort.each { |child| add_readable_path(child, denied_paths, paths) }
      else
        paths << path.to_s
      end
    rescue Errno::EACCES, Errno::ENOENT
      nil
    end

    sig { returns(::Pathname) }
    def root_path
      ::Pathname.new("/")
    end

    sig { params(path: String).returns(Integer) }
    def open_path(path)
      file_descriptor = self.class.open_path(path)
      raise_system_call_error("open") if file_descriptor.negative?

      file_descriptor
    end

    sig { params(file_descriptor: Integer).void }
    def close_file_descriptor(file_descriptor)
      raise_system_call_error("close") if self.class.close_file_descriptor(file_descriptor).negative?
    end

    sig { params(operation: String).void }
    def raise_system_call_error(operation)
      raise SystemCallError.new(operation, self.class.last_error)
    end
  end
end
