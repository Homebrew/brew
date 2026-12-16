# typed: strict
# frozen_string_literal: true

module Stdenv
  %w[O1 O0].each do |opt|
    define_method opt do
      send(:remove_from_cflags, /-O./)
      send(:append_to_cflags, "-#{opt}")
    end
  end

  sig { returns(T.any(String, Pathname)) }
  def determine_cc
    s = super
    begin
      return Formula["llvm"].opt_bin/"clang" if s == "llvm_clang"
    rescue FormulaUnavailableError
      # Don't fail and just let callee handle Pathname("llvm_clang")
    end

    DevelopmentTools.locate(s) || Pathname(s)
  end
  private :determine_cc

  sig { returns(Pathname) }
  def determine_cxx
    dir, base = Pathname(determine_cc).split
    dir/base.to_s.sub("gcc", "g++").sub("clang", "clang++")
  end
  private :determine_cxx

  GNU_GCC_VERSIONS.each do |n|
    define_method(:"gcc-#{n}") do
      super()
      send(:set_cpu_cflags)
    end
  end

  sig { void }
  def clang
    super
    CC_FLAG_VARS.each do |key|
      self[key] = fetch(key).sub(/-Xarch_#{Hardware::CPU.arch_32_bit} (-march=\S*)/, '\1') if key?(key)
    end
    set_cpu_cflags
  end

  sig { void }
  def cxx11
    append "CXX", "-std=c++11"
    libcxx
  end

  sig { void }
  def libcxx
    append "CXX", "-stdlib=libc++" if compiler == :clang
  end
end
