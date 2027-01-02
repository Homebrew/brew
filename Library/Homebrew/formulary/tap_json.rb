# typed: strict
# frozen_string_literal: true

require "package_json"

module Formulary
  # A tap supplies data. Only Homebrew defines the methods that execute it.
  module TapJSON
    JSONData = Homebrew::PackageJSON
    private_constant :JSONData

    RECIPES = T.let({
      autotools: ["configure", "make install"],
      cmake:     ["cmake", "cmake --build", "cmake --install"],
      meson:     ["meson setup", "meson compile", "meson install"],
      go:        ["go build"],
      rust:      ["cargo install"],
      zig:       ["zig build"],
    }.freeze, T::Hash[Symbol, T::Array[String]])

    sig { params(data: Homebrew::PackageJSON::Data, path: Pathname).returns(T.class_of(Formula)) }
    def self.load(data, path:)
      JSONData.validate!(data, path:, identity: "name", keys: %w[
        license revision compatibility_version mirrors depends_on install post_install test bottle
      ])
      steps = JSONData.strings(data.fetch("install"), "install")
      if !RECIPES.value?(steps) && steps != ["configure", "make", "make install"]
        raise ArgumentError, "Unsupported install steps: #{steps.inspect}"
      end

      klass = Class.new(::Formula)
      klass.deny_network_access!
      klass.desc JSONData.string(data["desc"], "desc") if data.key?("desc")
      klass.homepage JSONData.string(data["homepage"], "homepage") if data.key?("homepage")
      klass.url JSONData.string(data.fetch("url"), "url")
      version = JSONData.string(data.fetch("version"), "version")
      klass.version version if klass.version.to_s != version
      klass.sha256 JSONData.string(data.fetch("sha256"), "sha256")
      klass.license JSONData.string(data["license"], "license") if data.key?("license")
      klass.revision JSONData.integer(data["revision"], "revision") if data.key?("revision")
      if data.key?("compatibility_version")
        klass.compatibility_version JSONData.integer(data["compatibility_version"], "compatibility_version")
      end
      JSONData.strings(data.fetch("mirrors", []), "mirrors").each { |value| klass.mirror JSONData.url(value) }
      dependencies(klass, data.fetch("depends_on", {}))
      bottle(klass, data["bottle"]) if data.key?("bottle")
      build(klass, steps)
      commands(klass, data)
      klass
    rescue KeyError, TypeError => e
      raise ArgumentError, e.message
    end

    sig { params(klass: T.class_of(Formula), value: Object).void }
    private_class_method def self.bottle(klass, value)
      spec = JSONData.object(value, keys: %w[root_url rebuild files manifest_sha256])
      files = spec.fetch("files")
      raise ArgumentError, "Missing bottle files" if !files.is_a?(Hash) || files.empty?

      klass.bottle do
        root_url JSONData.url(spec["root_url"]) if spec.key?("root_url")
        rebuild JSONData.integer(spec["rebuild"], "rebuild") if spec.key?("rebuild")
        manifest_sha256 JSONData.checksum(spec["manifest_sha256"]) if spec.key?("manifest_sha256")
        files.each do |tag, file|
          if tag != "all" && OnSystem::VALID_OS_ARCH_TAGS.none? { |platform| platform.to_s == tag }
            raise ArgumentError, "Invalid bottle tag: #{tag}"
          end

          entry = JSONData.object(file, keys: %w[sha256 cellar])
          digest = JSONData.checksum(entry.fetch("sha256"))

          cellar = JSONData.string(entry.fetch("cellar"), "cellar")
          case cellar
          when "any", "any_skip_relocation", "any_shorter"
            raise ArgumentError, "Invalid cellar for all" if tag == "all" && cellar == "any_shorter"

            sha256 cellar: cellar.to_sym, tag.to_sym => digest
          when %r{\A/(?!/)}
            raise ArgumentError, "Invalid bottle cellar: #{cellar}" if Pathname(cellar).cleanpath.to_s != cellar

            sha256 cellar:, tag.to_sym => digest
          else
            raise ArgumentError, "Invalid bottle cellar: #{cellar}"
          end
        end
      end
    end

    sig { params(klass: T.class_of(Formula), values: Object).void }
    private_class_method def self.dependencies(klass, values)
      raise ArgumentError, "Expected an object for depends_on" unless values.is_a?(Hash)

      values.each do |name, type|
        raise ArgumentError, "Invalid dependency: #{name}" unless Utils::Path.valid_package_name?(name)

        case type
        when "build", "test" then klass.depends_on name => type.to_sym
        when "runtime" then klass.depends_on name
        else raise ArgumentError, "Invalid dependency type: #{type}"
        end
      end
    end

    sig { params(klass: T.class_of(Formula), steps: T::Array[String]).void }
    private_class_method def self.build(klass, steps)
      if ["go build", "cargo install", "zig build"].include?(steps.first)
        klass.define_method(:fetch) do
          T.bind(self, Formula)

          case steps.first
          when "go build" then system "go", "mod", "download"
          when "cargo install" then system "cargo", "fetch", *std_cargo_fetch_args
          when "zig build" then system "zig", "build", "--fetch=all"
          end
        end
      end

      klass.define_method(:install) do
        T.bind(self, Formula)

        steps.each do |step|
          case step
          when "configure" then system "./configure", *std_configure_args
          when "make" then system "make"
          when "make install" then system "make", "install"
          when "cmake" then system "cmake", "-S", ".", "-B", "build", *std_cmake_args
          when "cmake --build" then system "cmake", "--build", "build"
          when "cmake --install" then system "cmake", "--install", "build"
          when "meson setup" then system "meson", "setup", "build", *std_meson_args
          when "meson compile" then system "meson", "compile", "-C", "build", "--verbose"
          when "meson install" then system "meson", "install", "-C", "build"
          when "go build" then system "go", "build", *std_go_args
          when "cargo install" then system "cargo", "install", *std_cargo_args
          when "zig build" then system "zig", "build", *std_zig_args
          end
        end
      end
    end

    sig { params(klass: T.class_of(Formula), data: Homebrew::PackageJSON::Data).void }
    private_class_method def self.commands(klass, data)
      parse_commands(data, "post_install").each do |command, args|
        klass.post_install_steps { run command, args:, base: :prefix }
      end
      tests = parse_commands(data, "test")
      return if tests.empty?

      klass.test do
        T.bind(self, Formula)

        tests.each do |command, args, input, output|
          result = SystemCommand.run!(prefix/command, args:, input:)
          if output && result.stdout.exclude?(output)
            raise "Expected #{command} output to include #{output.inspect}, got #{result.stdout.inspect}"
          end
        end
      end
    end

    sig {
      params(data: Homebrew::PackageJSON::Data, phase: String)
        .returns(T::Array[[String, T::Array[String], String, T.nilable(String)]])
    }
    private_class_method def self.parse_commands(data, phase)
      steps = data.fetch(phase, [])
      raise ArgumentError, "Expected an array for #{phase}" unless steps.is_a?(Array)

      keys = %w[run args]
      keys += %w[stdin output] if phase == "test"
      steps.map do |value|
        step = JSONData.object(value, keys:)
        command = JSONData.string(step.fetch("run"), "run")
        if !%r{\A(?:bin|sbin|libexec)/(?:[\w+@.-]+/)*[\w+@.-]+\z}.match?(command) ||
           command.split("/").intersect?(%w[. ..])
          raise ArgumentError, "Invalid run path: #{command}"
        end

        args = JSONData.strings(step.fetch("args", []), "args")
        raise ArgumentError, "Invalid template in args" if args.any? { |arg| arg.include?("{{") }

        input = JSONData.string(step.fetch("stdin", ""), "stdin", blank: true)
        output = JSONData.string(step["output"], "output") if step.key?("output")
        [command, args, input, output]
      end
    end
  end
end
