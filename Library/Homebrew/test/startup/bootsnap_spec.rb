# typed: strict
# frozen_string_literal: true

RSpec.describe Homebrew::Bootsnap do
  sig { params(gem_home: Pathname).returns(String) }
  def bootsnap_key(gem_home)
    stdout, stderr, status = Open3.capture3(
      { "HOMEBREW_NO_BOOTSNAP" => "1" },
      *HOMEBREW_RUBY_EXEC_ARGS,
      "-rrubygems", "-e", <<~RUBY, gem_home, HOMEBREW_LIBRARY_PATH/"startup/bootsnap.rb"
        Gem.paths = { "GEM_HOME" => ARGV.fetch(0), "GEM_PATH" => ARGV.fetch(0) }
        require ARGV.fetch(1)
        puts Homebrew::Bootsnap.key
      RUBY
    )
    raise stderr unless status.success?

    stdout.chomp
  end

  describe "::key" do
    it "changes when an optional or core gem changes" do
      gem_home = mktmpdir
      gems = gem_home/"gems"
      (gems/"sorbet-runtime-1.0").mkpath
      original_key = bootsnap_key(gem_home)

      (gems/"json-3.0.2").mkpath
      optional_gem_key = bootsnap_key(gem_home)

      (gems/"sorbet-runtime-1.0").rmdir
      (gems/"sorbet-runtime-2.0").mkpath
      core_gem_key = bootsnap_key(gem_home)

      expect([optional_gem_key == original_key, core_gem_key == optional_gem_key]).to eq([false, false])
    end
  end

  describe "::load!" do
    it "does not error when the configured gem path is unavailable" do
      with_env(HOMEBREW_BOOTSNAP_GEM_PATH: "#{TEST_TMPDIR}/missing-bootsnap", HOMEBREW_NO_BOOTSNAP: nil) do
        expect { described_class.load! }.not_to raise_error
      end
    end

    context "with cached gem load paths" do
      sig { returns(Pathname) }
      subject(:cache) { mktmpdir }

      sig { returns(Pathname) }
      def load_path_cache = cache/"bootsnap/load-path-cache"

      sig { returns(Pathname) }
      def gem_directories = cache/"bootsnap/gem-directories"

      sig { returns(Pathname) }
      def compile_cache = cache/"bootsnap/compile-cache-iseq/cache"

      before do
        write_test_file(load_path_cache, "stale")
        gem_directories.write("old-gem-1.0")
        write_test_file(compile_cache, "")
        allow(described_class).to receive_messages(enabled?: true, cache_dir: cache.to_s)
        allow(Dir).to receive(:children).with(File.join(Gem.paths.path, "gems")).and_return(["new-gem-1.0"])
        allow(Bootsnap).to receive(:setup)
      end

      sig { returns(T::Boolean) }
      let(:stale_cache_removed) do
        described_class.load!
        !load_path_cache.exist?
      end

      it "invalidates the load path cache and retains compiled files" do
        removed = stale_cache_removed
        load_path_cache.write("current")
        described_class.load!

        expect([removed, load_path_cache.read, gem_directories.read, compile_cache.exist?])
          .to eq([true, "current", "new-gem-1.0", true])
      end

      it "leaves stale caches untouched in read-only mode" do
        ENV["HOMEBREW_BOOTSNAP_READONLY"] = "1"
        described_class.load!

        expect([load_path_cache.read, gem_directories.read]).to eq(["stale", "old-gem-1.0"])
      end

      it "ignores an unreadable cache in read-only mode" do
        ENV["HOMEBREW_BOOTSNAP_READONLY"] = "1"
        expect(Bootsnap).not_to receive(:setup)

        [Errno::EACCES, Errno::EPERM].each do |error|
          allow(File).to receive(:read).with(gem_directories.to_s).and_raise(error)
          described_class.load!
        end
      end

      it "uses a current cache in read-only mode" do
        ENV["HOMEBREW_BOOTSNAP_READONLY"] = "1"
        gem_directories.write("new-gem-1.0")
        expect(Bootsnap).to receive(:setup).with(hash_including(readonly: true))

        described_class.load!
      end
    end
  end

  describe "::reset!" do
    sig { returns(Pathname) }
    subject(:cache) { mktmpdir }

    sig { returns(Pathname) }
    let(:load_path_cache) { cache/"bootsnap/load-path-cache" }

    sig { returns(Pathname) }
    def compile_cache = cache/"bootsnap/compile-cache-iseq/cache"

    before do
      load_path_cache.dirname.mkpath
      load_path_cache.write("")
      write_test_file(compile_cache, "")
      allow(described_class).to receive_messages(enabled?: true, cache_dir: cache.to_s)
      allow(Bootsnap).to receive(:unload_cache!)
      allow(described_class).to receive(:load!)
    end

    it "removes the load path cache and keeps the compile cache" do
      described_class.reset!
      expect([load_path_cache.exist?, compile_cache.exist?]).to eq([false, true])
    end

    it "preserves the load path cache in read-only mode" do
      ENV["HOMEBREW_BOOTSNAP_READONLY"] = "1"
      described_class.reset!

      expect(load_path_cache).to be_a_file
    end
  end

  describe "::prewarm!" do
    it "compiles caches for common command load graphs in a detached background process", :aggregate_failures do
      with_env(HOMEBREW_BOOTSNAP_GEM_PATH: "gem/path", HOMEBREW_NO_BOOTSNAP: nil, HOMEBREW_TESTS: nil) do
        expect(Process).to receive(:spawn).with(
          *HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
          "-rglobal", "-rcmd/install", "-rcmd/fetch", "-rcmd/upgrade", "-e", "",
          hash_including(pgroup: true)
        ).and_return(12345)
        expect(Process).to receive(:detach).with(12345)

        described_class.prewarm!
      end
    end

    it "does nothing when Bootsnap is disabled" do
      with_env(HOMEBREW_BOOTSNAP_GEM_PATH: "gem/path", HOMEBREW_NO_BOOTSNAP: "1", HOMEBREW_TESTS: nil) do
        expect(Process).not_to receive(:spawn)

        described_class.prewarm!
      end
    end

    it "does not error when starting the prewarm process fails", :aggregate_failures do
      with_env(HOMEBREW_BOOTSNAP_GEM_PATH: "gem/path", HOMEBREW_NO_BOOTSNAP: nil, HOMEBREW_TESTS: nil) do
        expect(Process).to receive(:spawn).and_raise(Errno::EAGAIN)
        expect(Process).not_to receive(:detach)

        expect { described_class.prewarm! }.not_to raise_error
      end
    end

    it "does not error when detaching the prewarm process fails", :aggregate_failures do
      with_env(HOMEBREW_BOOTSNAP_GEM_PATH: "gem/path", HOMEBREW_NO_BOOTSNAP: nil, HOMEBREW_TESTS: nil) do
        expect(Process).to receive(:spawn).and_return(12345)
        expect(Process).to receive(:detach).with(12345).and_raise(Errno::ECHILD)

        expect { described_class.prewarm! }.not_to raise_error
      end
    end

    it "does nothing in tests" do
      with_env(HOMEBREW_BOOTSNAP_GEM_PATH: "gem/path", HOMEBREW_NO_BOOTSNAP: nil, HOMEBREW_TESTS: "1") do
        expect(Process).not_to receive(:spawn)

        described_class.prewarm!
      end
    end
  end
end
