# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Extract
      sig { override.void }
      def run
        if (tap_with_name = args.named.first&.then { Tap.with_formula_name(it) })
          source_tap, name = tap_with_name
        else
          name = args.named.fetch(0).downcase
          source_tap = CoreTap.instance
        end
        raise TapFormulaUnavailableError.new(source_tap, name) unless source_tap.installed?

        destination_tap = Tap.fetch(args.named.fetch(1))
        unless Homebrew::EnvConfig.developer?
          odie "Cannot extract formula to homebrew/core!" if destination_tap.core_tap?
          odie "Cannot extract formula to homebrew/cask!" if destination_tap.core_cask_tap?
          odie "Cannot extract formula to the same tap!" if destination_tap == source_tap
        end
        destination_tap.install unless destination_tap.installed?

        repo = source_tap.path
        start_rev = args.git_revision || "HEAD"
        pattern = if source_tap.core_tap?
          [source_tap.new_formula_path(name), repo/"Formula/#{name}.rb"].uniq
        else
          # A formula can technically live in the root directory of a tap or in any of its subdirectories
          [repo/"#{name}.rb", repo/"**/#{name}.rb"]
        end

        rev = T.let(nil, T.nilable(String))
        formula = T.let(nil, T.nilable(Formula))
        version = args.version
        ohai "Searching repository history"
        if args.version
          version_segments = Gem::Version.new(version).segments if Gem::Version.correct?(version)
          result = ""
          loop do
            rev = rev.nil? ? start_rev : "#{rev}~1"
            rev, (path,) = Utils::Git.last_revision_commit_of_files(repo, pattern, before_commit: rev)
            if rev.nil? && source_tap.shallow?
              odie <<~EOS
                Could not find #{name} but #{source_tap} is a shallow clone!
                Try again after running:
                  git -C "#{source_tap.path}" fetch --unshallow
              EOS
            elsif rev.nil? || path.nil?
              odie "Could not find #{name}! The formula or version may not have existed."
            end

            file = repo/path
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
          rev, (path,) = Utils::Git.last_revision_commit_of_files(repo, pattern, before_commit: start_rev)
          odie "Could not find #{name}! The formula or version may not have existed." if rev.nil? || path.nil?
          file = repo/path
          formula = formula_at_revision(repo, name, file, rev)
          result = Utils::Git.file_at_commit(repo, file, rev)
        end
        odie "Could not find #{name}! The formula or version may not have existed." if formula.nil?
        version ||= formula.version

        # The class name has to be renamed to match the new filename,
        # e.g. Foo version 1.2.3 becomes FooAT123 and resides in Foo@1.2.3.rb.
        class_name = Formulary.class_s(name)

        # The version can only contain digits with decimals in between.
        version_string = version.to_s
                                .sub(/\D*(.+?)\D*$/, "\\1")
                                .gsub(/\D+/, ".")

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
    end
  end
end
