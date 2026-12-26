# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class GistLogs
      # Truncates a text string to fit within a byte size constraint,
      # preserving character encoding validity. The returned string will
      # be not much longer than the specified max_bytes, though the exact
      # shortfall or overrun may vary.
      sig { params(str: String, max_bytes: Integer, options: T::Hash[Symbol, T.untyped]).returns(String) }
      def self.truncate_text_to_approximate_size(str, max_bytes, options = {})
        front_weight = options.fetch(:front_weight, 0.5)
        raise "opts[:front_weight] must be between 0.0 and 1.0" if front_weight < 0.0 || front_weight > 1.0
        return str if str.bytesize <= max_bytes

        glue = "\n[...snip...]\n"
        max_bytes_in = [max_bytes - glue.bytesize, 1].max
        bytes = str.dup.force_encoding("BINARY")
        glue_bytes = glue.encode("BINARY")
        n_front_bytes = (max_bytes_in * front_weight).floor
        n_back_bytes = max_bytes_in - n_front_bytes
        front = bytes.byteslice(0, n_front_bytes).to_s
        back = bytes.byteslice(bytes.bytesize - n_back_bytes, n_back_bytes).to_s
        out = front + glue_bytes + back
        out.force_encoding("UTF-8")
        out.encode!("UTF-16", invalid: :replace)
        out.encode!("UTF-8")
        out
      end

      private

      sig { params(dir: Pathname, basedir: Pathname).returns(T::Hash[String, { content: String }]) }
      def load_logs(dir, basedir = dir)
        logs = {}
        if dir == basedir
          cache = HOMEBREW_CACHE.expand_path
          root = HOMEBREW_LOGS.ascend.include?(cache) ? cache : HOMEBREW_LOGS
          dir.relative_path_from(root).descend do |path|
            return logs unless (root/path).lstat.directory?
          end
        end

        dir.children.sort.each do |file|
          stat = file.lstat
          if stat.directory?
            logs.merge! load_logs(file, basedir)
          elsif stat.file?
            File.open(file, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |log|
              next unless log.stat.file?

              contents = log.size.positive? ? log.read : "empty log"
              # small enough to avoid GitHub "unicorn" page-load-timeout errors
              max_file_size = 1_000_000
              contents = GistLogs.truncate_text_to_approximate_size(contents, max_file_size, front_weight: 0.2)
              logs[file.relative_path_from(basedir).to_s.tr("/", ":")] = { content: contents }
            end
          end
        rescue Errno::ENOENT, Errno::ELOOP
          next
        end

        logs
      rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP
        {}
      end
    end
  end
end
