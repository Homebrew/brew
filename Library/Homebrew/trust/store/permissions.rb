# typed: strict
# frozen_string_literal: true

module Homebrew
  module Trust
    module Store
      sig { params(path: Pathname, description: String).void }
      def ensure_secure_trust_store_directory!(path, description)
        existed = path.exist?
        path.mkpath
        path.chmod(0700) unless existed
        assert_secure_trust_store_path!(path, path.stat, description)
      end
      private :ensure_secure_trust_store_directory!

      sig { params(path: Pathname, stat: File::Stat, description: String).void }
      def assert_secure_trust_store_path!(path, stat, description)
        if stat.uid != Process.euid
          raise InsecureTrustStoreError,
                "Refusing to write insecure trust store: #{description} #{path} is not owned by the current user."
        end

        return if stat.mode.nobits?(022)

        raise InsecureTrustStoreError,
              "Refusing to write insecure trust store: #{description} #{path} is group or world writable."
      end
      private :assert_secure_trust_store_path!

      # Serialises trust store mutations so concurrent processes or threads
      # (e.g. parallel `brew bundle` installs) cannot lose entries in the
      # read-modify-write cycle.
      sig {
        type_parameters(:U).params(_block: T.proc.returns(T.type_parameter(:U))).returns(T.type_parameter(:U))
      }
      def with_trust_store_lock(&_block)
        lock_path = Pathname.new("#{trust_file}.lock")
        ensure_secure_trust_store_directory!(lock_path.dirname, "trust store directory")
        File.open(lock_path, File::RDWR | File::CREAT, 0600) do |lock_file|
          lock_file.flock(File::LOCK_EX)
          yield
        end
      end
      private :with_trust_store_lock
    end
  end
end
