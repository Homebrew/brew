# typed: strict
# frozen_string_literal: true

require "abstract_command"
require "utils/bottles"
require "utils/git"
require "formulary"
require "software_spec"
require "tap"

module Homebrew
  module DevCmd
    class Extract < AbstractCommand
      cmd_args do
        usage_banner "`extract` [`--cask`] [`--version=`] [`--git-revision=`] [`--force`] <formula>|<cask> <tap>"
        description <<~EOS
          Look through repository history to find the most recent version of <formula> and
          create a copy in <tap>. Specifically, the command will create the new
          formula file at <tap>`/Formula/`<formula>`@`<version>`.rb`. If the tap is not
          installed yet, attempt to install/clone the tap before continuing. To extract
          a formula from a tap that is not `homebrew/core` use its fully-qualified form of
          <user>`/`<repo>`/`<formula>.

          With `--cask`, copy <cask> to <tap>`/Casks/`<cask>`.rb`, or to
          <tap>`/Casks/`<cask>`@`<version>`.rb` if `--version` is passed. Any `deprecate!`
          and `disable!` stanzas are removed.
        EOS
        switch "--formula", "--formulae",
               description: "Treat the named argument as a formula. This is the default."
        switch "--cask", "--casks",
               description: "Treat the named argument as a cask."
        flag   "--git-revision=",
               description: "Search for the specified <version> starting at <revision> instead of HEAD."
        flag   "--version=",
               description: "Extract the specified <version> instead of the most recent."
        switch "-f", "--force",
               description: "Overwrite the destination formula or cask if it already exists."

        conflicts "--formula", "--cask"

        named_args [:formula, :cask, :tap], number: 2, without_api: true
      end

      sig { override.void }
      def run
        return extract_cask if args.cask?

        input = args.named.fetch(0)
        source_tap, name = Tap.with_formula_name(input) || [CoreTap.instance, input.downcase]
        raise TapFormulaUnavailableError.new(source_tap, name) unless source_tap.installed?

        destination_tap = Tap.fetch(args.named.fetch(1))
        validate_extraction_taps(source_tap, destination_tap)
        destination_tap.install unless destination_tap.installed?

        repo = source_tap.path
        version = args.version
        formula, result, rev = find_formula_revision(source_tap, name, version)
        version ||= formula.version

        # The class name has to be renamed to match the new filename,
        # e.g. Foo version 1.2.3 becomes FooAT123 and resides in Foo@1.2.3.rb.
        class_name = Formulary.class_s(name)

        version_string = numeric_version(version.to_s)

        # Remove any existing version suffixes, as a new one will be added later.
        name.sub!(/\b@.*\z\b/i, "")
        versioned_name = Formulary.class_s("#{name}@#{version_string}")
        result = Utils::Bottles.without_bottle_stanza(result, class_name)
        result.sub!("class #{class_name} < Formula", "class #{versioned_name} < Formula")

        path = destination_tap.path/"Formula/#{name}@#{version_string}.rb"
        if path.exist?
          unless args.force?
            odie <<~EOS
              Destination formula already exists: #{path}
              To overwrite it and continue anyways, run:
                brew extract --force --version=#{version} #{name} #{destination_tap.name}
            EOS
          end
          odebug "Overwriting existing formula at #{path}"
          path.delete
        end
        ohai "Writing formula for #{name} at #{version} from revision #{rev} to:", path
        path.dirname.mkpath
        path.write result

        patches = formula.patchlist + formula.resources.flat_map(&:patches)
        patches.grep(LocalPatch).map { |patch| Pathname(patch.file).cleanpath }.uniq.each do |patch_file|
          patch_contents = Utils::Git.file_at_commit(repo, patch_file, rev)
          odie "Could not find #{patch_file} at revision #{rev}!" if patch_contents.blank?

          patch_path = destination_tap.path/patch_file
          if patch_path.exist?
            next if patch_path.read == patch_contents

            odie <<~EOS unless args.force?
              Destination patch already exists: #{patch_path}
              To overwrite it and continue anyways, run:
                brew extract --force --version=#{version} #{name} #{destination_tap.name}
            EOS
            odebug "Overwriting existing patch at #{patch_path}"
            patch_path.delete
          end
          ohai "Writing #{patch_file} from revision #{rev} to:", patch_path
          patch_path.dirname.mkpath
          patch_path.write patch_contents
        end
      end

      private

      # The version can only contain digits with decimals in between.
      sig { params(version: String).returns(String) }
      def numeric_version(version)
        version.sub(/\D*(.+?)\D*$/, "\\1").gsub(/\D+/, ".")
      end

      sig { params(source_tap: Tap, destination_tap: Tap).void }
      def validate_extraction_taps(source_tap, destination_tap)
        return if Homebrew::EnvConfig.developer?

        odie "Cannot extract to homebrew/core!" if destination_tap.core_tap?
        odie "Cannot extract to homebrew/cask!" if destination_tap.core_cask_tap?
        odie "Cannot extract to the same tap!" if destination_tap == source_tap
      end

      sig { params(repo: Pathname, name: String, file: Pathname, rev: String).returns(T.nilable(Formula)) }
      def formula_at_revision(repo, name, file, rev)
        return if rev.empty?

        contents = Utils::Git.last_revision_of_file(repo, file, before_commit: rev)
        contents.gsub!("@url=", "url ")
        contents.gsub!("require 'brewkit'", "require 'formula'")
        contents = Utils::Bottles.without_bottle_stanza(contents, Formulary.class_s(name))
        with_monkey_patch { Formulary.from_contents(name, file, contents, ignore_errors: true) }
      end

      sig { params(_block: T.proc.void).returns(T.untyped) }
      def with_monkey_patch(&_block)
        DependencyCollector.clear_cache

        BottleSpecification.class_eval do
          if method_defined?(:method_missing) || private_method_defined?(:method_missing)
            send(:alias_method, :old_method_missing, :method_missing)
            send(:private, :old_method_missing)
          end
          define_method(:method_missing) do |*_|
            # do nothing
          end
          send(:private, :method_missing)
        end

        Module.class_eval do
          if method_defined?(:method_missing) || private_method_defined?(:method_missing)
            send(:alias_method, :old_method_missing, :method_missing)
            send(:private, :old_method_missing)
          end
          define_method(:method_missing) do |*_|
            # do nothing
          end
          send(:private, :method_missing)
        end

        Resource.class_eval do
          if method_defined?(:method_missing) || private_method_defined?(:method_missing)
            send(:alias_method, :old_method_missing, :method_missing)
            send(:private, :old_method_missing)
          end
          define_method(:method_missing) do |*_|
            # do nothing
          end
          send(:private, :method_missing)
        end

        DependencyCollector.class_eval do
          if method_defined?(:parse_symbol_spec) || private_method_defined?(:parse_symbol_spec)
            send(:alias_method, :old_parse_symbol_spec, :parse_symbol_spec)
            send(:private, :old_parse_symbol_spec)
          end
          define_method(:parse_symbol_spec) do |*_|
            # do nothing
          end
          send(:private, :parse_symbol_spec)
        end

        yield
      ensure
        BottleSpecification.class_eval do
          if method_defined?(:old_method_missing) || private_method_defined?(:old_method_missing)
            send(:alias_method, :method_missing, :old_method_missing)
            send(:private, :method_missing)
            send(:undef_method, :old_method_missing)
          end
        end

        restore_method_missing

        Resource.class_eval do
          if method_defined?(:old_method_missing) || private_method_defined?(:old_method_missing)
            send(:alias_method, :method_missing, :old_method_missing)
            send(:private, :method_missing)
            send(:undef_method, :old_method_missing)
          end
        end

        DependencyCollector.class_eval do
          if method_defined?(:old_parse_symbol_spec) || private_method_defined?(:old_parse_symbol_spec)
            send(:alias_method, :parse_symbol_spec, :old_parse_symbol_spec)
            send(:private, :parse_symbol_spec)
            send(:undef_method, :old_parse_symbol_spec)
          end
        end
        DependencyCollector.clear_cache
      end

      sig { params(source_tap: Tap, name: String, version: T.nilable(String)).returns([Formula, String, String]) }
      def find_formula_revision(source_tap, name, version)
        repo = source_tap.path
        start_rev = args.git_revision || "HEAD"
        pattern = formula_paths(source_tap, name, repo)

        rev = T.let(nil, T.nilable(String))
        formula = T.let(nil, T.nilable(Formula))
        ohai "Searching repository history"
        if version
          version_segments = Gem::Version.new(version).segments if Gem::Version.correct?(version)
          result = ""
          loop do
            rev = rev.nil? ? start_rev : "#{rev}~1"
            rev, file = last_package_revision(source_tap, pattern, name, rev, check_shallow: true)
            result = Utils::Git.last_revision_of_file(repo, file, before_commit: rev)
            if result.empty?
              odebug "Skipping revision #{rev} - file is empty at this revision"
              next
            end

            formula = formula_at_revision(repo, name, file, rev)
            break if formula.nil? || formula.version == version

            if version_segments && Gem::Version.correct?(formula.version.to_s)
              test_formula_version_segments = Gem::Version.new(formula.version.to_s).segments
              if version_segments.length < test_formula_version_segments.length
                odebug "Apply semantic versioning with #{test_formula_version_segments}"
                break if version_segments == test_formula_version_segments.first(version_segments.length)
              end
            end

            odebug "Trying #{formula.version} from revision #{rev} against desired #{version}"
          end
        else
          rev, file = last_package_revision(source_tap, pattern, name, start_rev, check_shallow: false)
          formula = formula_at_revision(repo, name, file, rev)
          result = Utils::Git.file_at_commit(repo, file, rev)
        end
        odie "Could not find #{name}! The formula or version may not have existed." if formula.nil?
        [formula, result, rev]
      end

      sig {
        params(source_tap: Tap, pattern: T::Array[Pathname], name: String, before_commit: String,
               check_shallow: T::Boolean).returns([String, Pathname])
      }
      def last_package_revision(source_tap, pattern, name, before_commit, check_shallow:)
        rev, (path,) = Utils::Git.last_revision_commit_of_files(source_tap.path, pattern, before_commit:)
        if rev.nil? && check_shallow && source_tap.shallow?
          odie <<~EOS
            Could not find #{name} but #{source_tap} is a shallow clone!
            Try again after running:
              git -C "#{source_tap.path}" fetch --unshallow
          EOS
        elsif rev.nil? || path.nil?
          package_type = args.cask? ? "cask" : "formula"
          odie "Could not find #{name}! The #{package_type} or version may not have existed."
        end

        [rev, source_tap.path/path]
      end

      sig { void }
      def restore_method_missing
        Module.class_eval do
          if method_defined?(:old_method_missing) || private_method_defined?(:old_method_missing)
            send(:alias_method, :method_missing, :old_method_missing)
            send(:private, :method_missing)
            send(:undef_method, :old_method_missing)
          end
        end
      end

      sig { params(source_tap: Tap, name: String, repo: Pathname).returns(T::Array[Pathname]) }
      def formula_paths(source_tap, name, repo)
        if source_tap.core_tap?
          [source_tap.new_formula_path(name), repo/"Formula/#{name}.rb"].uniq
        else
          # A formula can technically live in the root directory of a tap or in any of its subdirectories
          [repo/"#{name}.rb", repo/"**/#{name}.rb"]
        end
      end
    end
  end
end

require "dev-cmd/extract/cask"
