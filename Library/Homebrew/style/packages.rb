# typed: strict
# frozen_string_literal: true

module Homebrew
  module Style
    # Match both installed tap paths and Git's physical checkout paths for symlinked taps.
    sig { params(path: Pathname).returns(T.nilable(String)) }
    def self.package_schema(path)
      return if path.extname != ".jsonc"

      absolute_path = path.expand_path.to_s
      { "formula" => CoreTap.instance.path/"Formula",
        "cask"    => CoreCaskTap.instance.path/"Casks" }.each do |type, dir|
        return type if absolute_path.start_with?("#{dir}/")
        return type if dir.parent.symlink? && dir.directory? && absolute_path.start_with?("#{dir.realpath}/")
      end
      nil
    end

    sig { params(path: Pathname).returns(T::Array[Pathname]) }
    def self.package_files(path)
      return [] unless path.directory?
      return [] if [HOMEBREW_PREFIX, HOMEBREW_REPOSITORY].include?(path)

      glob = path.to_s.match?(%r{(?:\A|/)(?:Casks|Formula)(?:/|\z)}) ? "**/*.jsonc" : "{Casks,Formula}/**/*.jsonc"
      path.glob(glob).select { |file| file.file? && package_schema(file) }
    end
    private_class_method :package_files

    sig { params(errors: T::Array[T::Hash[String, T.untyped]]).void }
    def self.print_package_errors(errors)
      errors.each do |file|
        file.fetch("offenses").each { |offense| onoe "#{file.fetch("path")}: #{offense.fetch("message")}" }
      end
    end
    private_class_method :print_package_errors

    sig { params(files: T::Array[Pathname]).returns(T::Array[T::Hash[String, T.untyped]]) }
    def self.check_packages(files)
      return [] if files.empty?

      require "json_schemer"
      require "package_json"

      files.group_by { |file| package_schema(file) }.flat_map do |type, paths|
        identity = if type == "formula"
          "name"
        else
          "token"
        end
        schema = JSONSchemer.schema(HOMEBREW_LIBRARY_PATH/"data/schemas/#{type}.json", regexp_resolver: "ecma")
        paths.filter_map do |path|
          errors = begin
            data = PackageJSON.decode(path.read, jsonc: true)
            messages = schema.validate(data).map { |error| error.fetch("error") }
            if data.key?(identity) && data[identity] != path.stem
              messages << "Package #{identity} must match the filename"
            end
            messages
          rescue JSON::ParserError, ArgumentError => e
            [e.message]
          end
          next if errors.empty?

          offenses = errors.map do |message|
            { "cop_name" => "Homebrew/PackageJSON", "message" => message, "severity" => "error", "corrected" => false,
              "location" => { "line" => 1, "column" => 1 } }
          end
          { "path" => path.to_s, "offenses" => offenses }
        end
      end
    end
    private_class_method :check_packages
  end
end
