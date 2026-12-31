# typed: strict
# frozen_string_literal: true

require "sandbox"
require "securerandom"
require "utils/bottles"

module Homebrew
  module TestBot
    # Verify a newly built, pinned bottle before its JSON is merged into the formula.
    class ShorterPrefix
      include Utils::Output::Mixin

      PARENT = Pathname.new("/opt/hb").freeze
      COMMAND_TIMEOUT_SECONDS = T.let(5 * 60, Integer)

      # Setup and bottle verification can run in separate test-bot processes.
      # Keep in sync with the bottle JSON check in .github/workflows/tests.yml.
      sig { returns(T::Boolean) }
      def self.available?
        PARENT.directory? && !PARENT.symlink? && PARENT.writable? && PARENT.executable?
      end

      sig { params(formula: Formula, bottle: Pathname, json: Pathname).void }
      def initialize(formula, bottle, json)
        @formula = formula
        @bottle = T.let(bottle.realpath, Pathname)
        @json = T.let(json.realpath, Pathname)
      end

      sig { params(checksums: T::Hash[Pathname, String], mark_bottle: T::Boolean).void }
      def verify(checksums, mark_bottle:)
        return if !self.class.available? || !@formula.test_defined?

        metadata = JSON.parse(@json.read)
        bottle = metadata.dig(@formula.full_name, "bottle").to_h
        tag = Utils::Bottles.tag
        return if bottle["cellar"] != tag.default_cellar
        return if bottle.fetch("tags").keys != [tag.to_s]

        entry = bottle.fetch("tags").fetch(tag.to_s)
        digest = checksums.fetch(@bottle)
        raise "archive checksum mismatch" if entry.fetch("sha256") != digest
        raise "sandbox unavailable" if !Sandbox.available? || Sandbox.nested_sandbox?

        with_prefix do |prefix, repo|
          cellar = prefix/"Cellar"
          brew(prefix, repo, "install", @bottle)
          if @formula.deps.any?(&:test?)
            brew(prefix, repo, "install", "--formula", "--only-dependencies", "--include-test", @formula.full_name)
          end

          dependencies = entry.dig("tab", "runtime_dependencies").to_a.map do |dep|
            cellar/Utils.name_from_full_name(dep.fetch("full_name"))/dep.fetch("pkg_version")
          end
          verify_receipts(cellar, dependencies)

          brew(prefix, repo, "linkage", "--test")
          brew(prefix, repo, "test", @formula.full_name)
        end

        raise "archive checksum changed" if @bottle.sha256 != digest
        raise "JSON checksum changed" if @json.sha256 != checksums.fetch(@json)

        if mark_bottle
          bottle["cellar"] = BottleSpecification::ANY_SHORTER_CELLAR.to_s
          contents = JSON.pretty_generate(metadata)
          @json.atomic_write(contents)
          checksums[@json] = Digest::SHA256.hexdigest(contents)
        end
        ohai "Verified :any_shorter for #{@formula.full_name} (#{tag}, #{digest})"
      rescue => e
        GitHub::Actions.without_workflow_commands do
          opoo_without_github_actions_annotation(
            "Could not verify :any_shorter for #{@formula.full_name}: #{e.message}",
          )
        end
      end

      private

      sig { params(cellar: Pathname, dependencies: T::Array[Pathname]).void }
      def verify_receipts(cellar, dependencies)
        kegs = cellar.glob("*/*")
        dependencies.each do |keg|
          raise "missing runtime dependency #{keg}" unless kegs.include?(keg)
        end
        target = cellar/@formula.name/@formula.pkg_version.to_s
        raise "missing keg #{target}" unless kegs.include?(target)

        kegs.each do |keg|
          receipt = Tab.from_file(keg/AbstractTab::FILENAME)
          raise "#{keg} was not poured from a bottle" unless receipt.poured_from_bottle
          next if keg != target
          next if receipt.relocated_build_prefix == HOMEBREW_PREFIX.to_s && receipt.relocated_files

          raise "missing build-prefix relocation in #{keg}"
        end
      end

      sig { params(block: T.proc.params(prefix: Pathname, repo: Pathname).void).void }
      def with_prefix(&block)
        # Exercise the boundary one byte below the platform default, even for padded builds.
        parent = PARENT.realpath
        suffix_length = Homebrew::DEFAULT_PREFIX.bytesize - 1 - "#{parent}/".bytesize
        raise "no room for a shorter prefix under #{parent}" unless suffix_length.positive?

        prefix = parent/SecureRandom.alphanumeric(suffix_length)
        ohai "Testing #{@formula.full_name} at #{prefix} (#{prefix.to_s.bytesize} bytes)"
        prefix.mkdir(0700)
        begin
          # A symlink directly to the build checkout can pick up its existing Cellar.
          Dir.mktmpdir("brew-shorter", HOMEBREW_TEMP) do |dir|
            repo = Pathname(dir)
            (repo/"bin").mkdir
            FileUtils.cp HOMEBREW_BREW_FILE.realpath, repo/"bin/brew"
            (repo/"Library").make_symlink HOMEBREW_LIBRARY
            (prefix/"bin").mkdir
            (prefix/"bin/brew").make_symlink repo/"bin/brew"
            cellar = prefix/"Cellar"
            cellar.mkdir
            raise "unexpected prefix" if brew(prefix, repo, "--prefix") != prefix.to_s
            raise "unexpected Cellar" if brew(prefix, repo, "--cellar") != cellar.to_s

            yield prefix, repo
          end
        ensure
          FileUtils.remove_entry_secure(prefix)
        end
      end

      sig { params(prefix: Pathname, repo: Pathname, args: T.any(String, Pathname)).returns(String) }
      def brew(prefix, repo, *args)
        command = args.first.to_s
        sandbox = Sandbox.new
        hidden_prefixes = [HOMEBREW_PREFIX.to_s, Homebrew::DEFAULT_PREFIX].uniq
        hidden_prefixes.each { |path| sandbox.deny_read_path path }
        sandbox.deny_read_path HOMEBREW_CELLAR
        sandbox.deny_read_home
        # On macOS the last matching rule wins. Ruby needs to stat both directories
        # to resolve its executable inside a padded prefix.
        hidden_prefixes.each { |path| sandbox.allow_read_metadata path }
        sandbox.allow_read path: HOMEBREW_LIBRARY, type: :subpath
        sandbox.allow_read path: @bottle
        sandbox.allow_read path: @json
        sandbox.allow_read path: prefix, type: :subpath
        sandbox.allow_write_path prefix
        # `brew install` checks repository writability. Landlock would also grant writes to bin/brew.
        sandbox.allow_write path: repo, type: :literal if command == "install" && Sandbox.full_write_isolation?
        sandbox.deny_write_path HOMEBREW_LIBRARY
        if command == "test" && !@formula.class.network_access_allowed?(:test)
          sandbox.deny_all_network
        end

        path = "#{prefix}/bin:#{prefix}/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
        env = {
          "PATH"                        => path,
          "HOMEBREW_PATH"               => path,
          "HOMEBREW_CACHE"              => "#{prefix}/cache",
          "HOMEBREW_LOGS"               => "#{prefix}/logs",
          "HOMEBREW_NO_INSTALL_CLEANUP" => "1",
          "HOMEBREW_BOOTSNAP_READONLY"  => "1",
        }
        result = sandbox.capture(
          prefix/"bin/brew", args:, env:, print_stderr: false, must_succeed: false, timeout: COMMAND_TIMEOUT_SECONDS
        )
        unless result.success?
          output = result.merged_output.lines.last(Homebrew::EnvConfig.fail_log_lines.to_i).join
          raise "brew #{args.join(" ")} failed\n#{output}"
        end

        result.stdout.chomp
      end
    end
  end
end
