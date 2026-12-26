# typed: strict
# frozen_string_literal: true

class GitHubRunnerMatrix
  private

  sig { returns(T::Array[TestRunnerFormula]) }
  def transition_formulae
    return @transition_formulae if @transition_formulae

    transition = BottleTransition.new
    covered = @testing_formulae.select { |formula| transition.required?(formula.formula) }
    needed_names = []
    testing_names = @testing_formulae.map(&:name)

    Homebrew::SimulateSystem.with(os: BottleTransition::MACOS, arch: :arm) do
      covered.each do |formula|
        dependencies = transition_dependencies(formula.name, testing_names)
        missing = dependencies.reject do |dependency|
          dependency_formula = dependency.to_formula
          if testing_names.include?(dependency.name)
            candidate = TestRunnerFormula.new(dependency_formula)
            candidate.compatible?(platform: :macos, arch: :arm64,
                                  macos_version: BottleTransition.tag.to_macos_version)
          else
            dependency_formula.bottle_specification.tag?(BottleTransition.tag, no_older_versions: true)
          end
        end
        if missing.present?
          missing_names = missing.map(&:name).join(", ")
          opoo <<~EOS
            Skipping #{formula.name}'s #{BottleTransition.tag} build: unavailable dependencies: #{missing_names}.
            Resolve these dependencies and retry CI before publishing.
          EOS
          next
        end

        needed_names << formula.name
        needed_names.concat(dependencies.map(&:name) & testing_names)
      end
    end
    transition_formulae = @testing_formulae.select { |formula| needed_names.include?(formula.name) }
    @transition_formulae = T.let(transition_formulae, T.nilable(T::Array[TestRunnerFormula]))
    transition_formulae
  end

  sig { params(name: String, testing_names: T::Array[String]).returns(T::Array[Dependency]) }
  def transition_dependencies(name, testing_names)
    Formulary.factory(name).recursive_dependencies do |dependent, dependency|
      next Dependable::PRUNE if dependency.optional?

      if dependency.test? && !dependency.build? && testing_names.exclude?(dependency.name) &&
         transition_test_dependency_bottled?(dependency.to_formula)
        next Dependable::PRUNE
      end
      if dependency.is_a?(UsesFromMacOSDependency) && dependency.use_macos_install?
        next Dependable::PRUNE
      end
      next unless dependent.is_a?(Formula)
      next unless dependency.build?
      next if testing_names.include?(dependent.name)

      Dependable::PRUNE unless dependent.bottle_specification.tag?(Utils::Bottles.tag(:all))
    end
  end

  sig { params(formula: Formula).returns(T::Boolean) }
  def transition_test_dependency_bottled?(formula)
    spec = formula.bottle_specification
    if spec.tag?(Utils::Bottles.tag(:all))
      return formula.deps.all? { |dependency| transition_test_dependency_bottled?(dependency.to_formula) }
    end

    # Runner selection also runs on Linux, without macOS bottle fallback.
    spec.collector.tags.any? do |tag|
      tag.macos? && tag.standardized_arch == BottleTransition.tag.standardized_arch &&
        tag.to_macos_version <= BottleTransition.tag.to_macos_version
    end
  end

  sig { params(runner: GitHubRunner).returns(T::Array[TestRunnerFormula]) }
  def compatible_testing_formulae(runner)
    @compatible_testing_formulae[runner] ||= begin
      macos_version = runner.macos_version
      tag = Utils::Bottles::Tag.new(system: macos_version&.to_sym || runner.platform, arch: runner.arch)

      transition_runner = BottleTransition.active? && macos_version&.to_sym == BottleTransition::MACOS
      testing_formulae = transition_runner ? transition_formulae : @testing_formulae

      testing_formulae.select { |formula| formula.compatible_with_tag?(tag) }
    end
  end
end
