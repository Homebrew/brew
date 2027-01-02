# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      private

      sig { params(undo: T::Array[T.proc.void]).void }
      def restore_checkout(undo)
        error = T.let(nil, T.nilable(StandardError))
        undo.reverse_each do |restore|
          restore.call
        rescue => e
          onoe e.message if error
          error ||= e
        end
        raise error if error
      end

      sig { params(formula: String, old_mirrors: T::Array[String], new_mirrors: T::Array[String]).void }
      def check_for_mirrors(formula, old_mirrors, new_mirrors)
        return if new_mirrors.present? || old_mirrors.empty?

        if args.force?
          opoo "#{formula}: Removing all mirrors because a `--mirror=` argument was not specified."
        else
          odie <<~EOS
            #{formula}: a `--mirror=` argument for updating the mirror URL(s) was not specified.
            Use `--force` to remove all mirrors.
          EOS
        end
      end

      sig { params(old_url: String, old_version: String, new_version: String).returns(String) }
      def update_url(old_url, old_version, new_version)
        # Blocks keep backslash sequences in the new version literal.
        new_url = old_url.gsub(old_version) { new_version }
        new_url.gsub!(old_version.tr(".", "_")) { new_version.tr(".", "_") } if old_version.include?(".")

        return new_url if (old_version_parts = old_version.split(".")).length < 2
        return new_url if (new_version_parts = new_version.split(".")).length != old_version_parts.length

        partial_old_version = old_version_parts[0..-2]&.join(".")
        partial_new_version = new_version_parts[0..-2]&.join(".")
        return new_url if partial_old_version.blank? || partial_new_version.blank?

        new_url.gsub(%r{/(v?)#{Regexp.escape(partial_old_version)}/}) do
          "/#{Regexp.last_match(1)}#{partial_new_version}/"
        end
      end

      sig {
        params(formula_or_resource: T.any(Formula, Resource), new_version: T.nilable(String), url: String,
               specs: T.any(String, Symbol, T::Class[AbstractDownloadStrategy]))
          .returns(T::Array[T.untyped])
      }
      def fetch_resource_and_forced_version(formula_or_resource, new_version, url, **specs)
        # Name it so each resource gets a distinct download cache path
        resource_name = formula_or_resource.name if formula_or_resource.is_a?(Resource)
        resource = Resource.new(resource_name)
        resource.url(url, **specs)
        resource.owner = if formula_or_resource.is_a?(Formula)
          Resource.new(formula_or_resource.name)
        else
          owner = formula_or_resource.owner
          raise "Owner of Resource#{formula_or_resource.name} is nil" if owner.nil?

          Resource.new(owner.name)
        end
        forced_version = new_version && new_version != resource.version.to_s
        resource.version(new_version) if forced_version
        odie "Couldn't identify version, specify it using `--version=`." if resource.version.blank?
        [resource.fetch, forced_version]
      end

      sig { params(formula: Formula, contents: T.nilable(String)).returns(Version) }
      def formula_version(formula, contents = nil)
        reload_formula(formula, contents).version
      end

      sig { params(formula: Formula, contents: T.nilable(String)).returns(Formula) }
      def reload_formula(formula, contents = nil)
        spec = :stable
        name = formula.name
        path = formula.path
        if contents.present?
          Formulary.from_contents(name, path, contents, spec)
        else
          Formulary.from_path(path, spec)
        end
      end

      sig {
        params(formula: Formula, tap_remote_repo: String, version: T.nilable(String), url: T.nilable(String),
               tag: T.nilable(String)).void
      }
      def check_new_version(formula, tap_remote_repo, version: nil, url: nil, tag: nil)
        if version.nil?
          return if args.version.present? || url.blank?

          version = Version.detect(url, tag: tag.presence).to_s
          return if version.blank?
        end

        check_throttle(formula, version)
        check_pull_requests(formula, tap_remote_repo, version:) unless args.write_only?
      end
    end
  end
end
