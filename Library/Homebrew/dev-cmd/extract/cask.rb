# typed: strict
# frozen_string_literal: true

require "api"
require "cask"

module Homebrew
  module DevCmd
    class Extract
      private

      sig { void }
      def extract_cask
        input = args.named.fetch(0)
        source_tap, token = Tap.with_cask_token(input) || [CoreCaskTap.instance, input.downcase]
        version = args.version
        # The API only has the source of the most recent version.
        from_api = source_tap.core_cask_tap? && !source_tap.installed? && version.nil? && args.git_revision.nil?
        raise Cask::TapCaskUnavailableError.new(source_tap, token) if !source_tap.installed? && !from_api

        destination_tap = Tap.fetch(args.named.fetch(1))
        validate_extraction_taps(source_tap, destination_tap)
        destination_tap.install unless destination_tap.installed?

        Utils::GemSetup.install_bundler_gems!(groups: ["ast"])
        require "utils/ast"

        contents, rev = if from_api
          cask = Homebrew::API::Cask.source_download_cask(token)
          [File.read(cask.sourcefile_path.to_s), Homebrew::API::Internal.cask_tap_git_head]
        else
          find_cask_revision(source_tap, token, version)
        end

        # These are about homebrew/cask's plans for the cask and a disabled cask can't be installed.
        cask_ast = Utils::AST::CaskAST.new(contents)
        cask_ast.remove_stanzas(:deprecate!, :disable!)
        contents = cask_ast.process

        new_token = token
        if version
          version_suffix = version.match?(/\d/) ? numeric_version(version) : version
          new_token = "#{token.sub(/@.*\z/, "")}@#{version_suffix}"
          # The download and its contents are still named after the original token.
          contents = contents.gsub("\#{token}", token)
                             .sub(/^(\s*cask\s+)(["'])#{Regexp.escape(token)}\2/, "\\1\\2#{new_token}\\2")
        end

        path = destination_tap.new_cask_path(new_token)
        if path.exist? && !args.force?
          odie <<~EOS
            Destination cask already exists: #{path}
            To overwrite it and continue anyways, run:
              brew extract #{args.options_only.join(" ")} --force #{input} #{destination_tap.name}
          EOS
        end
        ohai "Writing cask for #{token} from revision #{rev} to:", path
        path.dirname.mkpath
        path.write contents
      end

      sig { params(source_tap: Tap, token: String, version: T.nilable(String)).returns([String, String]) }
      def find_cask_revision(source_tap, token, version)
        cask_dir = source_tap.cask_dir
        # Searching every subdirectory of homebrew/cask's history is slow.
        pattern = if source_tap.core_cask_tap?
          [source_tap.new_cask_path(token), cask_dir/"#{token}.rb"]
        else
          [cask_dir/"#{token}.rb", cask_dir/"**/#{token}.rb"]
        end
        before_commit = args.git_revision || "HEAD"

        ohai "Searching repository history"
        loop do
          rev, path = last_package_revision(source_tap, pattern, token, before_commit, check_shallow: !version.nil?)
          contents = Utils::Git.file_at_commit(source_tap.path, path, rev)
          return [contents, rev] if version.nil?

          versions = begin
            Utils::AST::CaskAST.new(contents).stanza_values(:version).map(&:to_s)
          rescue RuntimeError
            # Casks were Ruby classes until 2014.
            []
          end
          return [contents, rev] if versions.any? { |value| [value, value.split(",").first].include?(version) }

          odebug "Trying #{versions.join(", ")} from revision #{rev} against desired #{version}"
          before_commit = "#{rev}~1"
        end
      end
    end
  end
end
