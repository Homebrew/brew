# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class BumpFormulaPr
      private

      # TODO: Add support for resource URLs with options and resources inside
      # `on_os` or `on_arch` blocks.
      sig {
        params(
          formula:     Formula,
          resource:    Resource,
          new_version: String,
        ).returns(Symbol)
      }
      def update_resource_block!(formula, resource, new_version)
        old_version = resource.version.to_s
        ohai "Updating resource \"#{resource.name}\" from #{old_version} to #{new_version}"

        old_url = resource.url
        raise ArgumentError, "resource \"#{resource.name}\" has no URL" if old_url.nil?

        if resource.download_strategy <= GitDownloadStrategy
          old_tag = resource.specs[:tag].presence
          old_revision = resource.specs[:revision].presence

          # `specs` omits `using:`, so pass it through to keep an explicit strategy
          git_specs = {}
          if (using = resource.using.presence)
            git_specs[:using] = using
          end

          if old_tag
            git_specs[:tag] = tag = update_url(old_tag, old_version, new_version)
            if tag == old_tag
              opoo <<~EOS
                You need to bump resource "#{resource.name}" manually since the new tag
                and old tag are both:
                  #{tag}
              EOS
              return :tag_unchanged
            end
          elsif old_revision == old_version
            git_specs[:revision] = new_revision = new_version
          else
            opoo "Could not resolve a revision for resource \"#{resource.name}\" version #{new_version}."
            return :revision_unresolved
          end

          resource_path, forced_version = fetch_resource_and_forced_version(resource, new_version, old_url,
                                                                            **git_specs)
          new_revision ||= Utils.popen_read("git", "-C", resource_path.to_s, "rev-parse", "-q", "--verify",
                                            "HEAD").strip
          if new_revision.blank?
            opoo "Could not resolve a revision for resource \"#{resource.name}\" tag #{tag}."
            return :revision_unresolved
          end

          resource_name = resource.name
          formula_ast = Utils::AST::FormulaAST.new(formula.path.read)
          formula_ast.replace_resource_stanza_hash_value(resource_name, :url, :tag, tag) if tag
          if old_revision.present?
            formula_ast.replace_resource_stanza_hash_value(resource_name, :url, :revision, new_revision)
          end

          update_resource_version(formula_ast, resource_name, new_version, after: :url, forced_version:)

          formula.path.atomic_write(formula_ast.process)

          return :success
        end

        new_url = update_url(old_url, old_version, new_version)

        if new_url == old_url
          opoo <<~EOS
            You need to bump resource "#{resource.name}" manually since the new URL
            and old URL are both:
              #{new_url}
          EOS
          return :url_unchanged
        end

        new_mirrors = resource.mirrors.map do |mirror|
          update_url(mirror, old_version, new_version)
        end
        resource_path, forced_version = fetch_resource_and_forced_version(resource, new_version, new_url)
        Utils::Tar.validate_file(resource_path)
        new_hash = resource_path.sha256

        resource_name = resource.name
        formula_ast = Utils::AST::FormulaAST.new(formula.path.read)
        formula_ast.replace_resource_stanza_value(resource_name, :url, new_url, old_value: old_url)

        update_resource_mirrors_and_checksum(resource, resource_name, formula_ast, new_mirrors, new_hash)

        update_resource_version(formula_ast, resource_name, new_version, after: :sha256, forced_version:)

        formula.path.atomic_write(formula_ast.process)

        :success
      end

      sig {
        params(resource: Resource, resource_name: String, formula_ast: Utils::AST::FormulaAST,
               new_mirrors: T::Array[String], new_hash: String)
          .void
      }
      def update_resource_mirrors_and_checksum(resource, resource_name, formula_ast, new_mirrors, new_hash)
        resource.mirrors.each_with_index do |old_mirror, i|
          next if new_mirrors[i].blank?

          formula_ast.replace_resource_stanza_value(resource_name, :mirror, new_mirrors.fetch(i),
                                                    old_value: old_mirror)
        end

        if (old_checksum = resource.checksum&.hexdigest).present?
          formula_ast.replace_resource_stanza_value(resource_name, :sha256, new_hash, old_value: old_checksum)
        end
      end

      sig {
        params(formula_ast: Utils::AST::FormulaAST, resource_name: String, new_version: String, after: Symbol,
               forced_version: T.nilable(T::Boolean)).void
      }
      def update_resource_version(formula_ast, resource_name, new_version, after:, forced_version:)
        if formula_ast.resource_stanza?(resource_name, :version)
          formula_ast.replace_resource_stanza_value(resource_name, :version, new_version)
        elsif forced_version
          formula_ast.add_stanzas_after(after, [[:version, "version #{new_version.inspect}"]],
                                        parent: formula_ast.resource(resource_name))
        end
      end
    end
  end
end
