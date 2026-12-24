# typed: strict
# frozen_string_literal: true

class DevelopmentTools
  # Get the default C compiler.
  #
  # @api public
  sig { returns(Symbol) }
  def self.default_compiler
    :clang
  end

  sig { returns(Version) }
  def self.ld64_version
    Version::NULL
  end

  sig { returns(T.nilable(String)) }
  def self.clang_version_output
    @clang_version_output ||= if (path = locate("clang"))
      Utils.popen_read_text(path, "--version", err: :err)
    end
  end

  # Get the Clang version.
  #
  # @api public
  sig { returns(Version) }
  def self.clang_version
    @clang_version ||= if (build_version = clang_version_output&.[](/(?:clang|LLVM) version (\d+\.\d(?:\.\d)?)/, 1))
      Version.new(build_version)
    else
      Version::NULL
    end
  end

  # Get the Clang build version.
  #
  # @api public
  sig { returns(Version) }
  def self.clang_build_version
    if Homebrew::SimulateSystem.simulating? &&
       Homebrew::SimulateSystem.simulating_or_running_on_macos? &&
       MacOSVersion::SYMBOLS.key?(Homebrew::SimulateSystem.current_os)
      require "os/mac/xcode"
      clang_version = OS::Mac::CLT.latest_clang_version(
        macos: MacOSVersion.from_symbol(Homebrew::SimulateSystem.current_os),
      )
      return Version.new(clang_version.split(".", 2).fetch(0))
    end

    @clang_build_version ||= begin
      build_version = clang_version_output&.[](%r{clang(?:-| version [^ ]+ \(tags/RELEASE_)(\d{2,})}, 1)
      build_version ? Version.new(build_version) : Version::NULL
    end
  end

  # Get the LLVM Clang build version.
  #
  # @deprecated Query the required LLVM compiler with `--version` instead.
  # @api public
  sig { returns(Version) }
  def self.llvm_clang_build_version
    odeprecated "DevelopmentTools.llvm_clang_build_version", "the required LLVM compiler's `--version` output"

    llvm_clang_version
  end

  # @api private
  sig { returns(Version) }
  def self.llvm_clang_version
    @llvm_clang_version ||= begin
      path = Formula["llvm"].opt_prefix/"bin/clang"
      if path.executable? &&
         (build_version = Utils.popen_read_text(path, "--version", err: :err)[/clang version (\d+\.\d\.\d)/, 1])
        Version.new(build_version)
      else
        Version::NULL
      end
    rescue FormulaUnavailableError
      Version::NULL
    end
  end

  sig { returns(Pathname) }
  def self.host_gcc_path
    Pathname.new("/usr/bin/gcc")
  end

  # Get the GCC version.
  #
  # @api public
  sig { params(cc: String).returns(Version) }
  def self.gcc_version(cc = host_gcc_path.to_s)
    (@gcc_version ||= T.let({}, T.nilable(T::Hash[String, Version]))).fetch(cc) do
      path = HOMEBREW_PREFIX/"opt/#{CompilerSelector.preferred_gcc}/bin"/cc
      path = locate(cc) unless path.exist?
      version = if path &&
                   (build_version = Utils.popen_read_text(path, "--version", err: :err)[
                     /gcc(?:(?:-\d+(?:\.\d)?)? \(.+\))? (\d+\.\d\.\d)/, 1
                   ])
        Version.new(build_version)
      else
        Version::NULL
      end
      @gcc_version[cc] = version
    end
  end

  sig { void }
  def self.clear_version_cache
    @clang_version_output = T.let(nil, T.nilable(String))
    @clang_version = T.let(nil, T.nilable(Version))
    @clang_build_version = T.let(nil, T.nilable(Version))
    @llvm_clang_version = T.let(nil, T.nilable(Version))
    @gcc_version = T.let({}, T.nilable(T::Hash[String, Version]))
  end
end
