# typed: strict
# frozen_string_literal: true

class Build
  sig { params(staging: ResourceStageContext, staged: T::Boolean).void }
  def build_staged_formula(staging, staged:)
    with_env(
      # For head builds, HOMEBREW_FORMULA_PREFIX should include the commit,
      # which is not known until after the formula has been staged.
      HOMEBREW_FORMULA_PREFIX:    formula.prefix,
      # https://reproducible-builds.org/docs/build-path/
      HOMEBREW_FORMULA_BUILDPATH: formula.buildpath,
      # https://reproducible-builds.org/docs/source-date-epoch/
      SOURCE_DATE_EPOCH:          formula.source_modified_time.to_i.to_s,
      # Avoid make getting confused about timestamps.
      # https://github.com/Homebrew/homebrew-core/pull/87470
      TZ:                         "UTC0",
    ) do
      apply_patches unless staged
      if fetch_phase?
        formula.with_logging("fetch") { formula.fetch }
        if args.interactive?
          ohai "Entering interactive fetch mode..."
          puts "Type `exit` to continue to the offline build."
          Utils::Shell.interactive(formula)
        end
        if staging_path
          staging.quiet!
          staging.retain!
        end
      elsif args.interactive?
        ohai "Entering interactive mode..."
        puts <<~EOS
          Type `exit` to return and finalize the installation.
          Install to this prefix: #{formula.prefix}
        EOS

        if args.git?
          puts <<~EOS
            This directory is now a Git repository. Make your changes and then use:
              git diff | pbcopy
            to copy the diff to the clipboard.
          EOS
        end

        Utils::Shell.interactive(formula)
      else
        install_formula
      end
    end
  end
  private :build_staged_formula

  sig { void }
  def apply_patches
    if args.git?
      formula.selective_patch(is_data: false)
      system "git", "init"
      system "git", "add", "-A"
      formula.selective_patch(is_data: true)
    else
      formula.patch
    end
  end
  private :apply_patches

  sig { void }
  def install_formula
    formula.prefix.mkpath

    Pathname.activate_extensions!
    formula.install

    stdlibs = detect_stdlibs
    tab = Tab.create(formula, ENV.compiler, stdlibs.first)
    tab.write

    # Find and link metafiles
    buildpath = formula.buildpath
    raise "#{formula.full_name} has no build path" if buildpath.nil?

    formula.prefix.install_metafiles buildpath
    if formula.libexec.exist?
      require "metafiles"
      no_metafiles = formula.prefix.children.none? { |p| p.file? && Metafiles.copy?(p.basename.to_s) }
      formula.prefix.install_metafiles formula.libexec if no_metafiles
    end

    normalize_pod2man_outputs!(formula)
  end
  private :install_formula

  # Keep these environment variables in sync with `FormulaInstaller#build`
  # and `FormulaInstaller#run_fetch`.
  sig { returns(T.nilable(Pathname)) }
  def staging_path
    path = ENV.fetch("HOMEBREW_BUILD_STAGING_PATH", nil)
    return if path.nil?

    Pathname(path)
  end

  sig { returns(T::Boolean) }
  def fetch_phase? = ENV["HOMEBREW_BUILD_FETCH_PHASE"].present?

  sig { returns(T::Array[Symbol]) }
  def detect_stdlibs
    keg = Keg.new(formula.prefix)

    # The stdlib recorded in the install receipt is used during dependency
    # compatibility checks, so we only care about the stdlib that libraries
    # link against.
    keg.detect_cxx_stdlibs(skip_executables: true)
  end

  sig { params(formula: Formula).void }
  def fixopt(formula)
    path = if formula.linked_keg.directory? && formula.linked_keg.symlink?
      Utils::Path.resolved_path(formula.linked_keg)
    elsif formula.prefix.directory?
      formula.prefix
    elsif (children = formula.rack.children.presence) && children.size == 1 &&
          (first_child = children.first) && first_child.directory?
      first_child
    else
      raise
    end
    Keg.new(path).optlink(verbose: args.verbose?)
  rescue
    raise "Homebrew could not restore #{formula.opt_prefix}.\nTry `brew reinstall #{formula.full_name}`."
  end

  sig { params(formula: Formula).void }
  def normalize_pod2man_outputs!(formula)
    keg = Keg.new(formula.prefix)
    keg.normalize_pod2man_outputs!
  end
end
