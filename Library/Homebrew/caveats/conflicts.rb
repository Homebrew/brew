# typed: strict
# frozen_string_literal: true

class Caveats
  sig { returns(T::Array[[String, Pathname]]) }
  def shadowed_path_executables
    return [] if Homebrew::EnvConfig.no_path_shadow_check?
    return [] unless formula.any_version_installed?

    shadowed = shadowed_executables
    shadowed = shadowed.select { |_, shadower| sibling_keg_name(shadower) } if formula.keg_only? && !formula.linked?
    shadowed.sort_by(&:first)
  end

  sig { returns(T.nilable(String)) }
  def shadowed_path_text
    shadowed = shadowed_path_executables
    return if shadowed.empty?

    sibling, external = shadowed.partition { |_, shadower| sibling_keg_name(shadower) }
    blocks = []

    blocks << "#{shadowed_columns(external)}\n" if external.any?

    if sibling.any?
      blocks << <<~EOS
        #{shadowed_columns(sibling)}
        Run `brew link #{formula.name}` to switch to this version.
      EOS
    end

    s = blocks.join("\n").dup
    unless Homebrew::EnvConfig.no_env_hints?
      s << "To skip this PATH check, set `HOMEBREW_NO_PATH_SHADOW_CHECK=1`.\n"
      s << "Hide these hints with `HOMEBREW_NO_ENV_HINTS=1` (see `man brew`).\n"
    end
    s
  end

  # A warning that a linked sibling formula's commands are invoked by name
  # instead of this pinned formula's.
  sig { returns(T.nilable(String)) }
  def pinned_sibling_text
    siblings = shadowed_path_executables.filter_map { |_, path| path if sibling_keg_name(path) }
    shadower = siblings.find { |path| Keg.for(path).linked? }
    return unless shadower

    keg = Keg.for(shadower)
    name = formula.full_name
    advice = ["remove the pin, run:\n  brew unpin #{name}"]
    # `brew link` does not change commands found in a sibling's `opt` directory
    # and refuses formulae that are keg-only for another reason without `--force`.
    if siblings.all? { |path| [HOMEBREW_PREFIX/"bin", HOMEBREW_PREFIX/"sbin"].include?(path.dirname) } &&
       (!formula.keg_only? || formula.keg_only_reason&.versioned_formula?)
      advice << "switch to #{name}, run:\n  brew link #{name}"
      # `brew doctor` asks for unlinked formulae to be linked unless they are keg-only.
      advice.reverse! unless formula.keg_only?
    end
    <<~EOS
      #{name} is pinned, but #{keg.name} (#{keg.version}) is the linked version.
      To #{advice.join("\nOr to ")}
    EOS
  end

  private

  sig { params(shadowed: T::Array[[String, Pathname]]).returns(String) }
  def shadowed_columns(shadowed)
    shadowed.group_by { |_, shadower| [shadower.dirname, sibling_keg_name(shadower)] }
            .map do |(dir, sibling), executables|
      names = executables.map { |name, _| name }
      linked_sibling = sibling ? "linked #{sibling} " : ""
      columns = Formatter.columns(names, min_width: names.map(&:length).max.to_i)
      "Your shell uses these #{linked_sibling}commands from #{dir} instead of #{formula.name}'s:\n#{columns}"
    end.join
       .chomp
  end

  sig { params(shadower: Pathname).returns(T.nilable(String)) }
  def sibling_keg_name(shadower)
    target = shadower.realpath
    return unless target.to_s.start_with?("#{HOMEBREW_CELLAR.realpath}/")

    name = target.relative_path_from(HOMEBREW_CELLAR.realpath).each_filename.first
    return if name.nil? || name == formula.name

    family = [
      formula.unversioned_formula_name,
      formula.name,
      *formula.versioned_formulae_names,
    ].compact
    name if family.include?(name)
  rescue Errno::ENOENT
    nil
  end

  sig { returns(T::Array[[String, Pathname]]) }
  def shadowed_executables
    @shadowed_executables ||= [formula.opt_bin, formula.opt_sbin].flat_map do |dir|
      next [] unless dir.directory?

      dir.children.filter_map do |child|
        next if !child.file? || !child.executable?

        name = child.basename.to_s
        found = which(name, ORIGINAL_PATHS)
        next unless found
        next if found.realpath == child.realpath

        [name, found]
      rescue Errno::ENOENT
        nil
      end
    end
  end

  sig { returns(T.nilable(Keg)) }
  def keg
    return @keg if @keg

    keg = [formula.prefix, formula.opt_prefix, formula.linked_keg].filter_map do |d|
      Keg.new(Utils::Path.resolved_path(d))
    rescue
      nil
    end.first
    @keg = T.let(keg, T.nilable(Keg))
    keg
  end
end
