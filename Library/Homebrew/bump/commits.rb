# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bump
    sig { params(paths: T::Array[Pathname], message: String).void }
    def self.commit_files(paths, message)
      SystemCommand.safe_system "git", "add", args: paths
      Utils::Git.set_name_email!
      SystemCommand.safe_system "git", "commit", "--no-edit", "--verbose", "--message=#{message}", "--", args: paths
    end

    # Collect completed bumps even when another formula or cask failed.
    sig { params(file: String, tap: Tap, casks: T::Boolean).void }
    def self.prepare_prs(file, tap, casks: false)
      names = requested_packages(tap, casks:)
      type, *options = casks ? %w[casks] : %w[formulae --bump-synced]
      selection = if names.empty?
        tap.official? ? ["--auto", "--tap=#{tap.name}"] : ["--tap=#{tap.name}"]
      else
        ["--", *names.map { "#{tap.name}/#{it}" }]
      end
      Dir.mktmpdir do |directory|
        success = system HOMEBREW_BREW_FILE, "bump", "--#{type}", *options, "--write-pr-to=#{directory}",
                         *selection
        Homebrew.failed = true unless success
        files = Pathname(directory).glob("*.json")
        next if files.empty?

        max_matrix_jobs = 256
        opoo "Remaining bumps will be retried on the next run." if files.size > max_matrix_jobs
        proposals = files.first(max_matrix_jobs).to_h { |path| [path.basename(".json").to_s, JSON.parse(path.read)] }
        Pathname(file).atomic_write(JSON.generate(proposals))
        File.open(ENV.fetch("GITHUB_OUTPUT"), "a") { |io| io.puts "#{type}=#{proposals.keys.to_json}" }
      end
    end

    # Apply a prepared bump using the checked-out formulae or casks and workflow inputs as the reference.
    sig { params(file: String, name: String, tap: Tap, casks: T::Boolean).void }
    def self.commit_prepared_pr(file, name, tap, casks: false)
      type = casks ? "casks" : "formulae"
      requested = requested_packages(tap, casks:)
      alias_prefix = tap.core_tap? ? "" : "#{tap.name}/"
      allowed = allowed_bumps(tap, requested, alias_prefix, casks:)
      odie "Unexpected #{type} in the prepared bump." unless allowed.include?(name)

      proposal = JSON.parse(File.read(file)).fetch(name)
      version, packages = proposal.fetch_values("version", type)
      # `brew bump-cask-pr` replaces the separators allowed in cask versions in branch names.
      version_separators = casks ? ",:" : ""
      branch = "bump-#{name}-#{version.tr(version_separators, "-")}"
      validate_prepared_bump!(tap, name, version, packages, proposal.fetch("base"), type:, version_separators:)
      if casks
        # `brew bump-cask-pr` shortens versions in commit titles and names single-architecture bumps.
        title = proposal.fetch("title")
        branch += cask_branch_suffix(name, version, title)
      end
      SystemCommand.safe_system "git", "check-ref-format", "refs/heads/#{branch}"
      return if pull_request_for_branch?(tap, branch)
      return if changed_since_base?(tap, packages.keys, casks:)

      require "utils/ast"

      changes = prepared_changes(tap, packages, version, alias_prefix, casks:)
      tap.path.cd do
        SystemCommand.safe_system "git", "switch", "-c", branch
        changes.each do |path, contents, aliases|
          path.atomic_write(contents)
          source, destination = aliases
          FileUtils.mv source, destination if source && destination
          commit_files([path, *aliases], title || "#{path.basename(".rb")} #{version}")
        end
      end
      pr = proposal.slice("title", "body")
      File.open(ENV.fetch("GITHUB_OUTPUT"), "a") { |io| io.puts "branch=#{branch}", "pr=#{pr.to_json}" }
    end

    sig {
      params(tap: Tap, name: String, version: String, packages: T::Hash[String, String], base: String,
             type: String, version_separators: String)
        .void
    }
    private_class_method def self.validate_prepared_bump!(tap, name, version, packages, base, type:,
                                                          version_separators:)
      group = tap.synced_versions_formulae.find { |members| members.include?(name) } || [name]
      if base != ENV.fetch("GITHUB_SHA") || tap.git_head != base ||
         !version.match?(/\A[[:alnum:]][[:alnum:].+_#{version_separators}-]*\z/) ||
         !packages.key?(name) || (packages.keys - group).present?
        odie "Unexpected #{type}, version or base commit in the prepared bump."
      end
    end

    sig { params(name: String, version: String, title: String).returns(String) }
    private_class_method def self.cask_branch_suffix(name, version, title)
      versions = Regexp.union(version, version.split(",").fetch(0))
      architecture = title.match(/\A#{Regexp.escape(name)} #{versions}(?: \((arm|intel) only\))?\z/)
      odie "Unexpected title in the prepared bump." unless architecture
      architecture[1] ? "-#{architecture[1]}-only" : ""
    end

    # `setup-homebrew` checks out `GITHUB_SHA` but also fetches the default branch, which may be newer.
    sig { params(tap: Tap, names: T::Array[String], casks: T::Boolean).returns(T::Boolean) }
    def self.changed_since_base?(tap, names, casks:)
      paths = (casks ? tap.cask_files_by_name : tap.formula_files_by_name).fetch_values(*names)
      changed_files = tap.path.cd do
        Utils.safe_popen_read("git", "diff", "--name-only", "HEAD", "origin/HEAD", "--", *paths)
      end
      return false if changed_files.empty?

      opoo "Leaving #{Utils::Text.to_sentence(names)} for the next run due to newer commits in the tap."
      true
    end
    private_class_method :changed_since_base?

    sig {
      params(tap: Tap, packages: T::Hash[String, String], version: String, alias_prefix: String,
             casks: T::Boolean).returns(T::Array[[Pathname, String, T::Array[Pathname]]])
    }
    def self.prepared_changes(tap, packages, version, alias_prefix, casks:)
      destinations = Set.new
      packages.map do |package_name, contents|
        path = (casks ? tap.cask_files_by_name : tap.formula_files_by_name).fetch(package_name)
        unless (casks ? Utils::AST::CaskAST : Utils::AST::FormulaAST).valid_bump?(path.read, contents, version:)
          odie "Unexpected changes in the prepared bump for #{package_name}."
        end
        aliases = tap.alias_reverse_table
                     .fetch("#{alias_prefix}#{package_name}", [])
                     .map { Utils.name_from_full_name(it) }
        rename = Array(alias_update_pair(aliases, Version.new(version))).map { |a| tap.alias_dir/a }
        destination = rename.last
        if destination && (destination.exist? || destination.symlink? || !destinations.add?(destination))
          odie "Alias #{destination.basename} already exists or is proposed twice."
        end

        [path, contents, rename]
      end
    end
    private_class_method :prepared_changes

    sig {
      params(tap: Tap, requested: T::Array[String], alias_prefix: String, casks: T::Boolean)
        .returns(T::Array[String])
    }
    def self.allowed_bumps(tap, requested, alias_prefix, casks:)
      if requested.present? && casks
        requested
      elsif requested.present?
        requested.map { |arg| Utils.name_from_full_name(tap.alias_table.fetch("#{alias_prefix}#{arg}", arg)) }
      elsif tap.official?
        tap.autobump
      else
        (casks ? tap.cask_files_by_name : tap.formula_files_by_name).keys
      end
    end
    private_class_method :allowed_bumps
  end
end
