# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_specs
      formula = self.formula
      problem "HEAD-only (no stable download)" if head_only?(formula) && @core_tap

      stable = formula.stable
      head = formula.head
      check_spec(stable, "Stable") if stable
      check_spec(head, "HEAD") if head

      return unless @core_tap

      check_versioned_head(formula, head)

      return unless stable
      return unless (url = stable.url)

      version = stable.version.to_s
      problem "Stable: version (#{version}) is set to a string without a digit" unless /\d/.match?(version)

      if version.start_with?("HEAD")
        problem "Stable: non-HEAD version (#{version}) should not begin with `HEAD`"
      end

      throttle_rate = formula.livecheck.throttle
      throttle_days = formula.livecheck.throttle_days
      if throttle_days.nil? &&
         !throttle_rate.nil? &&
         !Livecheck.throttle_allows_bump?(formula, version, throttle_rate:, throttle_days:)
        problem "Should only be updated every #{throttle_rate} releases on multiples of #{throttle_rate}"
      end

      check_stable_url(stable, url, version)
    end

    private

    sig { params(formula: Formula, head: T.nilable(SoftwareSpec)).void }
    def check_versioned_head(formula, head)
      if head && @versioned_formula &&
         !formula.tap&.audit_exception(:versioned_head_spec_allowlist, formula.name)
        problem "Versioned formulae should not have a `head` spec"
      end
    end

    sig { params(stable: SoftwareSpec, url: String, version: String).void }
    def check_stable_url(stable, url, version)
      stable_url_version = Version.parse(url)
      stable_url_minor_version = stable_url_version.minor.to_i

      case url
      when /[\d._-](alpha|beta|rc\d)/
        matched = Regexp.last_match(1)
        version_prefix = version.sub(/\d+$/, "")
        return if formula.tap&.audit_exception :unstable_allowlist, formula.name, version_prefix
        return if formula.tap&.audit_exception :unstable_devel_allowlist, formula.name, version_prefix

        problem "Stable: version URLs should not contain `#{matched}`"
      when %r{download\.gnome\.org/sources}, %r{ftp\.gnome\.org/pub/GNOME/sources}i
        version_prefix = Version.new(version).major_minor
        return if [version_prefix, "all"].any? do |prefix|
          formula.tap&.audit_exception(:gnome_devel_allowlist, formula.name, prefix)
        end
        return if stable_url_version < Version.new("1.0")
        # All minor versions are stable in the new GNOME version scheme (which starts at version 40.0)
        # https://discourse.gnome.org/t/new-gnome-versioning-scheme/4235
        return if stable_url_version >= Version.new("40.0")
        return if stable_url_minor_version.even?

        problem "Stable: version (#{stable.version}) is a development release"
      when %r{isc\.org/isc/bind\d*/}i
        return if stable_url_minor_version.even?

        problem "Stable: version (#{stable.version}) is a development release"

      else
        check_release(stable, url, version) if @online
      end
    end

    sig { params(stable: SoftwareSpec, url: String, version: String).void }
    def check_release(stable, url, version)
      case url
      when %r{https?://gitlab\.com/([\w-]+)/([\w-]+)}
        owner, repo = release_repository(Regexp.last_match, "GitLab", url)
        tag = SharedAudits.gitlab_tag_from_url(url) || stable.specs[:tag] || version

        problem_if_output SharedAudits.gitlab_release(owner, repo, tag, formula:)
      when %r{^https://github\.com/([\w-]+)/([\w-]+)}
        owner, repo = release_repository(Regexp.last_match, "GitHub", url)
        tag = SharedAudits.github_tag_from_url(url) || stable.specs[:tag]

        return if tag.nil?

        problem_if_output SharedAudits.github_release(owner, repo, tag, formula:)
      when %r{^https://codeberg\.org/([\w-]+)/([\w-]+)}
        owner, repo = release_repository(Regexp.last_match, "Codeberg", url)
        tag = SharedAudits.forgejo_tag_from_url(url) || stable.specs[:tag]

        return if tag.nil?

        problem_if_output SharedAudits.forgejo_release(owner, repo, tag, formula:)
      end
    end

    sig { params(match: T.nilable(MatchData), forge: String, url: String).returns([String, String]) }
    def release_repository(match, forge, url)
      owner, repo = match&.captures
      raise "Could not determine the #{forge} owner and repository from #{url}" if owner.nil? || repo.nil?

      [owner, repo]
    end

    sig { params(spec: SoftwareSpec, name: String).void }
    def check_spec(spec, name)
      spec_name = name.downcase.to_sym
      except = @except.to_a
      if spec_name == :head &&
         formula.tap&.audit_exception(:head_non_default_branch_allowlist, formula.name, spec.specs[:branch])
        except << "head_branch"
      end

      audit_spec_resource(spec, spec_name, name, except)

      spec.resources.each_value do |resource|
        problem "Resource name should be different from the formula name" if resource.name == formula.name

        audit_spec_resource(resource, spec_name, "#{name} resource #{resource.name.inspect}", @except)
      end

      audit_external_patches(spec, name, spec_name)

      return if spec.patches.empty? || !@new_formula || !@core_tap

      new_formula_problem(
        "Formulae should not require patches to build. " \
        "Patches should be submitted and accepted upstream first.",
      )
    end

    sig { params(spec: SoftwareSpec, name: String, spec_name: Symbol).void }
    def audit_external_patches(spec, name, spec_name)
      (spec.patches + spec.resources.values.flat_map(&:patches)).grep(ExternalPatch).each do |patch|
        ra = ResourceAuditor.new(patch.resource, spec_name, core_tap: @core_tap)
        %w[checksum download_strategy].freeze.each do |audit|
          next if @except&.include?(audit) || (@only.present? && @only.exclude?(audit))

          ra.public_send(:"audit_#{audit}")
        end
        ra.problems.each { |message| problem "#{name} patch: #{message}" }
      end
    end
  end
end
