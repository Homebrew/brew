# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class PrUpload
      private

      # Writes the digest of the image index about to be uploaded into each
      # bottle block and commits it, so the block pins exactly what is uploaded.
      # A dry run does too: for GitHub Packages it has always written and
      # committed the bottle block and only left the registry untouched.
      sig {
        params(bottles_hash: T::Hash[String, T.untyped], manifest_sha256s: T::Hash[String, String],
               unbottled_formulae: T::Array[String]).void
      }
      def pin_manifests!(bottles_hash, manifest_sha256s, unbottled_formulae)
        bottles_hash.each do |formula_name, bottle_hash|
          formula = Utils::Bottles.formula_from_bottle_metadata(formula_name,
                                                                bottle_hash.fetch("formula").fetch("path"))
          manifest_sha256 = manifest_sha256s[formula_name]
          odebug "#{formula_name}: manifest_sha256 #{manifest_sha256.inspect}" if manifest_sha256

          if args.upload_only?
            # No image is built for a formula whose upload is skipped, e.g. as it is already uploaded.
            pinned_sha256 = formula.bottle_specification.manifest_sha256
            next if pinned_sha256.nil? || manifest_sha256.nil? || pinned_sha256 == manifest_sha256

            odie "#{formula_name}: bottle block pins manifest #{pinned_sha256} " \
                 "but #{manifest_sha256} would be uploaded!"
          end

          path = formula.path
          if manifest_sha256
            # The first `sha256` line of the block `brew bottle --merge --write` just wrote.
            path.atomic_write(path.read.sub(/^( *)bottle do\n(?:(?! *sha256 ).*\n)*/) do |block_start|
              "#{block_start}#{Regexp.last_match(1)}  manifest_sha256 \"#{manifest_sha256}\"\n"
            end)
          end
          next if args.no_commit?

          Utils::Git.set_name_email!
          Utils::Git.setup_gpg!
          path.parent.cd do
            action = unbottled_formulae.include?(formula_name) ? "add" : "update"
            version = bottle_hash.fetch("formula").fetch("pkg_version")
            message = "#{Utils.name_from_full_name(formula_name)}: #{action} #{version} bottle."
            SystemCommand.safe_system "git", "commit", "--no-edit", "--verbose", "--message=#{message}", "--", path
          end
        end
      end

      sig { params(bottles_hash: T::Hash[String, T.untyped]).returns(T::Boolean) }
      def github_releases?(bottles_hash)
        return @github_releases if @github_releases

        github_releases = bottles_hash.values.all? do |bottle_hash|
          root_url = bottle_hash["bottle"]["root_url"]
          url_match = root_url.match GitHubReleases::URL_REGEX
          _, _, _, tag = *url_match

          tag
        end
        @github_releases = T.let(github_releases, T.nilable(T::Boolean))
        github_releases
      end

      sig { params(bottles_hash: T::Hash[String, T.untyped]).returns(T::Boolean) }
      def github_packages?(bottles_hash)
        return @github_packages if @github_packages

        github_packages = bottles_hash.values.all? do |bottle_hash|
          bottle_hash["bottle"]["root_url"].match? GitHubPackages::URL_REGEX
        end
        @github_packages = T.let(github_packages, T.nilable(T::Boolean))
        github_packages
      end

      sig { returns(T::Array[String]) }
      def bottle_json_files
        Dir.glob("**/*", File::FNM_DOTMATCH, sort: false) do |entry|
          raise UsageError, "Unexpected symlink in bottle directory: #{entry.inspect}" if File.symlink?(entry)
        end

        Dir["*.bottle.json"]
      end

      sig { params(json_files: T::Array[String], args: T.untyped).returns(T::Hash[String, T.untyped]) }
      def bottles_hash_from_json_files(json_files, args)
        puts "Reading JSON files: #{json_files.join(", ")}" if args.verbose?

        bottles_hash = json_files.reduce({}) do |hash, json_file|
          incoming = JSON.parse(File.read(json_file))
          incoming.each do |name, bottle_hash|
            bottle = bottle_hash.fetch("bottle")
            bottle.fetch("tags").each_value do |tag|
              next unless tag.key?("local_filename")

              filename = tag.fetch("local_filename")
              next if filename.is_a?(String) && ["", ".", ".."].exclude?(filename) && Utils.safe_filename?(filename)

              raise UsageError, "Expected a bare local_filename in #{json_file}: #{filename.inspect}"
            end
            bottle["root_url"] = GitHubPackages.root_url_if_match(bottle["root_url"]) || bottle["root_url"]
            previous = hash[name]
            next unless previous
            next if previous.fetch("formula").slice("path", "pkg_version") ==
                    bottle_hash.fetch("formula").slice("path", "pkg_version") &&
                    previous.fetch("bottle").slice("root_url", "rebuild") ==
                    bottle_hash.fetch("bottle").slice("root_url", "rebuild")

            raise UsageError, "Inconsistent bottle metadata for #{name} in #{json_file}."
          end
          hash.deep_merge(incoming)
        end

        if args.root_url
          bottles_hash.each_value do |bottle_hash|
            bottle_hash["bottle"]["root_url"] = args.root_url
          end
        end

        bottles_hash
      end
    end
  end
end
