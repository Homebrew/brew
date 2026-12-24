# typed: strict
# frozen_string_literal: true

module SharedEnvExtension
  # Outputs the current compiler.
  # <pre># Do something only for the system clang
  # if ENV.compiler == :clang
  #   # modify CFLAGS CXXFLAGS OBJCFLAGS OBJCXXFLAGS in one go:
  #   ENV.append_to_cflags "-I ./missing/includes"
  # end</pre>
  sig { returns(T.any(Symbol, String)) }
  def compiler
    compiler = build_environment_state.compiler
    return compiler if compiler

    state = build_environment_state(writable: true)
    state.compiler = if (cc = state.cc)
      warn_about_non_apple_gcc(cc) if cc.match?(GNU_GCC_REGEXP)

      fetch_compiler(cc, "--cc")
    elsif (cc = homebrew_cc)
      warn_about_non_apple_gcc(cc) if cc.match?(GNU_GCC_REGEXP)

      compiler = fetch_compiler(cc, "HOMEBREW_CC")

      if (formula = state.formula)
        compilers = [compiler] + CompilerSelector.compilers
        compiler = CompilerSelector.select_for(formula, compilers, testing_formula: state.testing_formula)
      end

      compiler
    elsif (formula = state.formula)
      CompilerSelector.select_for(formula, testing_formula: state.testing_formula)
    else
      DevelopmentTools.default_compiler
    end
  end

  sig { returns(T.any(String, Pathname)) }
  def determine_cc
    case (cc = compiler)
    when Symbol
      COMPILER_SYMBOL_MAP.invert.fetch(cc)
    else
      cc
    end
  end
  private :determine_cc

  COMPILERS.each do |compiler|
    define_method(compiler) do
      T.bind(self, SharedEnvExtension)
      build_environment_state(writable: true).compiler = compiler

      send(:cc=, send(:determine_cc))
      send(:cxx=, send(:determine_cxx))
    end
  end

  sig { params(name: String).returns(Formula) }
  def gcc_version_formula(name)
    version = name[GNU_GCC_REGEXP, 1]
    gcc_version_name = "gcc@#{version}"

    gcc = Formulary.factory("gcc")
    # `version_suffix` is only defined by the `gcc` formula itself.
    if gcc.respond_to?(:version_suffix) && gcc.public_send(:version_suffix) == version # rubocop:disable Style/SendWithLiteralMethodName
      gcc
    else
      Formulary.factory(gcc_version_name)
    end
  end
  private :gcc_version_formula

  sig { params(name: String).void }
  def warn_about_non_apple_gcc(name)
    begin
      gcc_formula = gcc_version_formula(name)
    rescue FormulaUnavailableError => e
      raise <<~EOS
        Homebrew GCC requested, but formula #{e.name} not found!
      EOS
    end

    return if gcc_formula.opt_prefix.exist?

    raise <<~EOS
      The requested Homebrew GCC was not installed. You must:
        brew install #{gcc_formula.full_name}
    EOS
  end
  private :warn_about_non_apple_gcc

  private

  sig { params(val: T.any(String, Pathname)).void }
  def cc=(val)
    self["CC"] = self["OBJC"] = val.to_s
  end

  sig { params(val: T.any(String, Pathname)).void }
  def cxx=(val)
    self["CXX"] = self["OBJCXX"] = val.to_s
  end

  sig { returns(T.nilable(String)) }
  def homebrew_cc
    self["HOMEBREW_CC"]
  end

  sig { params(value: String, source: String).returns(Symbol) }
  def fetch_compiler(value, source)
    COMPILER_SYMBOL_MAP.fetch(value) do |other|
      case other
      when GNU_GCC_REGEXP
        other.to_sym
      else
        raise "Invalid value for #{source}: #{other}"
      end
    end
  end

  sig { void }
  def check_for_compiler_universal_support
    raise "Non-Apple GCC can't build universal binaries" if homebrew_cc&.match?(GNU_GCC_REGEXP)
  end
end
