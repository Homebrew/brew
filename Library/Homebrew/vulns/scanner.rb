# typed: strict
# frozen_string_literal: true

require "sbom"
require "livecheck/strategy/git"
require "utils/github/patch_inclusion"
require "vulns/identify"
require "vulns/osv"
require "vulns/vulnerability"

module Homebrew
  module Vulns
    class Scanner
      include Utils::Output::Mixin

      Finding = Struct.new(:name, :version, :tag, :repo_url, :open, :patched, keyword_init: true)

      class Results
        sig { returns(T::Array[Finding]) }
        attr_reader :findings

        sig { returns(Integer) }
        attr_reader :checked

        sig { returns(T::Array[String]) }
        attr_reader :skipped_formulae, :outdated_without_sbom

        sig {
          params(findings: T::Array[Finding], checked: Integer,
                 skipped_formulae: T::Array[String],
                 outdated_without_sbom: T::Array[String]).void
        }
        def initialize(findings:, checked:, skipped_formulae:, outdated_without_sbom: [])
          @findings = findings
          @checked = checked
          @skipped_formulae = skipped_formulae
          @outdated_without_sbom = outdated_without_sbom
        end

        sig { returns(Integer) }
        def skipped
          skipped_formulae.size
        end

        sig { returns(T::Boolean) }
        def any_open?
          findings.any? { |f| f.open.any? }
        end
      end

      MAX_VULN_FETCH_THREADS = 15
      private_constant :MAX_VULN_FETCH_THREADS

      SEVERITY_LEVELS = T.let(
        { low: 1, medium: 2, high: 3, critical: 4 }.freeze,
        T::Hash[Symbol, Integer],
      )
      private_constant :SEVERITY_LEVELS

      sig {
        params(formulae: T::Array[Formula], ignore_patches: T::Boolean, min_severity: T.nilable(Symbol),
               fix_type: T.nilable(Symbol)).void
      }
      def initialize(formulae, ignore_patches: true, min_severity: nil, fix_type: nil)
        @formulae = formulae
        @ignore_patches = ignore_patches
        min_severity_level = min_severity ? SEVERITY_LEVELS.fetch(min_severity) : 0
        @min_severity_level = T.let(min_severity_level, Integer)
        @fix_type = fix_type
        @patch_inclusion = T.let(GitHub::PatchInclusion.new, GitHub::PatchInclusion)
      end

      Target = Struct.new(:repo_url, :tag, :version, :source_tag, :revision, :versioned_archive, :from_installed_sbom,
                          :current_recipe_applies, keyword_init: true) do
        # Infer a tag only when the source archive names the version and one upstream tag matches.
        sig { returns(T.nilable(String)) }
        def release_tag
          return source_tag if source_tag
          return tag if revision
          return unless versioned_archive
          return @release_tag if defined?(@release_tag)

          @release_tag = T.let(nil, T.nilable(String))
          result = Livecheck::Strategy::Git.ls_remote_tags(repo_url)
          return if result[:messages].present?

          content = result[:content]
          return unless content.is_a?(String)

          candidates = [tag, "v#{tag}", "n#{tag}", "#{File.basename(repo_url)}-#{tag}"]
          matches = Livecheck::Strategy::Git.tags_from_content(content) & candidates
          @release_tag = matches.first if matches.one?
        end
      end
      private_constant :Target

      sig { returns(Results) }
      def scan
        queryable, skipped_formulae = @formulae.partition { |f| target_for(f) }
        skipped_formulae = skipped_formulae.map(&:full_name)
        outdated_without_sbom = queryable.select { |f| stale_target?(f) }.map(&:full_name)
        return Results.new(findings: [], checked: 0, skipped_formulae:, outdated_without_sbom:) if queryable.empty?

        targets = queryable.filter_map { |f| target_for(f) }
        batch = OSV.query_batch(targets.map { |t| { ecosystem: "GIT", name: t.repo_url, version: t.tag } })

        findings = queryable.each_with_index.filter_map do |formula, index|
          target = targets.fetch(index)
          ids = batch.fetch(index)
          next if ids.empty?

          vulns = fetch_vulnerabilities(ids)
                  .select { |v| v.affects_version?(target.tag) }
                  .select { |v| v.severity_level >= @min_severity_level }
          case @fix_type
          when :released
            vulns = vulns.select { |v| v.released_fix_available?(target.tag, target.repo_url) }
          when :patch
            vulns = vulns.select { |v| v.patch_fix_available?(target.tag, target.repo_url) }
          when :any
            vulns = vulns.select { |v| v.fix_available?(target.tag, target.repo_url) }
          when :none
            vulns = vulns.reject { |v| v.fix_available?(target.tag, target.repo_url) }
          when :unreleased
            vulns = vulns.reject { |v| v.released_fix_available?(target.tag, target.repo_url) }
          end
          # The current recipe can pin a different commit even at the installed version.
          if target.from_installed_sbom || formula.any_installed_prefix.nil?
            vulns.reject! { |v| fixed_in_release?(v, target) }
          end
          next if vulns.empty?

          open, patched = partition_patched(formula, target, vulns)
          next if open.empty? && patched.empty?

          Finding.new(
            name:     formula.full_name,
            version:  target.version,
            tag:      target.tag,
            repo_url: target.repo_url,
            open:,
            patched:,
          )
        end

        Results.new(findings:, checked: queryable.size, skipped_formulae:, outdated_without_sbom:)
      end
    end

    require_relative "scanner/targets"
    require_relative "scanner/fixes"
  end
end
