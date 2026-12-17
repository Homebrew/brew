# typed: strict
# frozen_string_literal: true

module UnpackStrategy
  sig { returns(T::Array[UnpackStrategyType]) }
  def self.strategies
    @strategies ||= T.let([
      Tar, # Needs to be before Bzip2/Gzip/Xz/Lzma/Zstd.
      Pax,
      Gzip,
      Dmg, # Needs to be before Bzip2/Xz/Lzma.
      Lzma,
      Xz,
      Zstd,
      Lzip,
      Air, # Needs to be before `Zip`.
      Jar, # Needs to be before `Zip`.
      LuaRock, # Needs to be before `Zip`.
      MicrosoftOfficeXml, # Needs to be before `Zip`.
      Zip,
      Pkg, # Needs to be before `Xar`.
      Xar,
      Ttf,
      Otf,
      Git,
      Mercurial,
      Subversion,
      Cvs,
      SelfExtractingExecutable, # Needs to be before `Cab`.
      Cab,
      Executable,
      Bzip2,
      Fossil,
      Bazaar,
      Compress,
      P7Zip,
      Sit,
      Rar,
      Lha,
    ].freeze, T.nilable(T::Array[UnpackStrategyType]))
  end
  private_class_method :strategies

  sig { params(name: String).returns(UnpackStrategyType) }
  def self.from_name(name)
    [*strategies, Directory, Dmg::Mount, Uncompressed].find { |strategy| strategy.name == name } ||
      raise(ArgumentError, "Unknown unpack strategy: #{name}")
  end

  sig { params(type: Symbol).returns(T.nilable(UnpackStrategyType)) }
  def self.from_type(type)
    odeprecated "the `:seven_zip` container type", ":p7zip" if type == :seven_zip

    type = {
      naked:     :uncompressed,
      nounzip:   :uncompressed,
      seven_zip: :p7zip,
    }.fetch(type, type)

    begin
      # The strategy class name is derived dynamically from the type.
      # rubocop:disable Sorbet/ConstantsFromStrings
      const_get(type.to_s.split("_").map(&:capitalize).join.gsub(/\d+[a-z]/, &:upcase))
      # rubocop:enable Sorbet/ConstantsFromStrings
    rescue NameError
      nil
    end
  end

  sig { params(extension: String).returns(T.nilable(UnpackStrategyType)) }
  def self.from_extension(extension)
    strategies.sort_by { |s| -(s.extensions.map(&:length).max || 0) }
              .find { |s| extension.end_with?(*s.extensions) }
  end

  sig { params(path: Path).returns(T.nilable(UnpackStrategyType)) }
  def self.from_magic(path)
    strategies.find { |s| s.can_extract?(path) }
  end

  sig {
    params(path: Pathname, prioritize_extension: T::Boolean, type: T.nilable(Symbol), ref_type: T.nilable(Symbol),
           ref: T.nilable(String), merge_xattrs: T::Boolean, temporary_directory: Pathname).returns(UnpackStrategy)
  }
  def self.detect(path, prioritize_extension: false, type: nil, ref_type: nil, ref: nil, merge_xattrs: false,
                  temporary_directory: HOMEBREW_TEMP)
    path = Path.new(path)
    strategy = from_type(type) if type

    if prioritize_extension && path.extname.present?
      strategy ||= from_extension(path.extname)

      strategy ||= strategies.find { |s| (s < Directory || s == Fossil) && s.can_extract?(path) }
    else
      strategy ||= from_magic(path)
      strategy ||= from_extension(path.extname)
    end

    strategy ||= Uncompressed
    if (replacement = DEPRECATED_STRATEGY_REPLACEMENTS[strategy.to_s])
      odeprecated strategy.to_s, replacement
    end

    strategy.new(path, ref_type:, ref:, merge_xattrs:, temporary_directory:)
  end
end
