# typed: strict
# frozen_string_literal: true

require "os/mac/mach/linkage"

# {Pathname} extension for dealing with Mach-O files.
module MachOShim
  extend T::Helpers

  requires_ancestor { Pathname }

  MachOFile = T.type_alias { T.any(MachO::MachOFile, MachO::FatFile) }
  private_constant :MachOFile

  sig { params(args: T.untyped).void }
  def initialize(*args)
    require "macho"

    @macho = T.let(nil, T.nilable(MachOFile))
    @mach_data = T.let(nil, T.nilable(T::Array[T::Hash[Symbol, Symbol]]))

    super
  end

  sig { returns(T.nilable(String)) }
  def dylib_id = macho.dylib_id

  sig { returns(MachOFile) }
  def macho
    require "macho"
    @macho ||= MachO.open(to_s)
  end
  private :macho

  sig { returns(T::Array[T::Hash[Symbol, Symbol]]) }
  def mach_data
    @mach_data ||= begin
      machos = []
      mach_data = []

      case (macho = self.macho)
      when MachO::FatFile
        machos = macho.machos
      else
        machos << macho
      end

      machos.each do |m|
        arch = case m.cputype
        when :x86_64, :i386, :ppc64, :arm64, :arm then m.cputype
        when :ppc then :ppc7400
        else :dunno
        end

        type = case m.filetype
        when :dylib, :bundle then m.filetype
        when :execute then :executable
        else :dunno
        end

        mach_data << { arch:, type: }
      end

      mach_data
    rescue MachO::NotAMachOError
      # Silently ignore errors that indicate the file is not a Mach-O binary ...
      []
    rescue
      # ... but complain about other (parse) errors for further investigation.
      onoe "Failed to read Mach-O binary: #{self}"
      raise if Homebrew::EnvConfig.developer?

      []
    end
  end
  private :mach_data

  sig { returns(T::Array[Symbol]) }
  def archs
    mach_data.map { |m| m.fetch :arch }
  end

  sig { returns(Symbol) }
  def arch
    case archs.length
    when 0 then :dunno
    when 1 then archs.fetch(0)
    else :universal
    end
  end

  sig { returns(T::Boolean) }
  def universal?
    arch == :universal
  end

  sig { returns(T::Boolean) }
  def i386?
    arch == :i386
  end

  sig { returns(T::Boolean) }
  def x86_64?
    arch == :x86_64
  end

  sig { returns(T::Boolean) }
  def ppc7400?
    arch == :ppc7400
  end

  sig { returns(T::Boolean) }
  def ppc64?
    arch == :ppc64
  end

  sig { returns(T::Boolean) }
  def dylib?
    mach_data.any? { |m| m.fetch(:type) == :dylib }
  end

  sig { returns(T::Boolean) }
  def mach_o_executable?
    mach_data.any? { |m| m.fetch(:type) == :executable }
  end

  alias binary_executable? mach_o_executable?

  sig { returns(T::Boolean) }
  def mach_o_bundle?
    mach_data.any? { |m| m.fetch(:type) == :bundle }
  end
end
