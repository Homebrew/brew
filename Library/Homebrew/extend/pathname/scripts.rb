# typed: strict
# frozen_string_literal: true

class Pathname
  # Writes an exec script in this folder for each target pathname.
  #
  # @api public
  sig { params(targets: T.any(T::Array[T.any(String, Pathname)], String, Pathname)).void }
  def write_exec_script(*targets)
    targets.flatten!
    if targets.empty?
      opoo "Tried to write exec scripts to #{self} for an empty list of targets"
      return
    end
    mkpath
    targets.each do |target|
      target = Pathname.new(target) # allow pathnames or strings
      join(target.basename).write <<~SH
        #!/bin/bash
        exec "#{target}" "$@"
      SH
    end
  end

  # Writes an exec script that sets environment variables.
  #
  # @api public
  sig {
    params(
      target:      T.any(Pathname, String),
      args_or_env: T.any(
        String, Pathname,
        T::Array[T.any(String, Pathname)],
        T::Hash[T.any(String, Symbol), T.any(String, Pathname)]
      ),
      env:         T.nilable(T::Hash[T.any(String, Symbol), T.any(String, Pathname)]),
    ).void
  }
  def write_env_script(target, args_or_env, env = nil)
    args = if env.nil?
      raise ArgumentError, "#{args_or_env.inspect} is not a Hash" unless args_or_env.is_a?(Hash)

      env = args_or_env
      nil
    elsif args_or_env.is_a?(Array)
      args_or_env.join(" ")
    else
      args_or_env
    end

    env_export = +""
    env.each { |key, value| env_export << "#{key}=\"#{value}\" " }

    dirname.mkpath

    write <<~SH
      #!/bin/bash
      #{env_export}exec "#{target}" #{args} "$@"
    SH
    chmod 0555
  end

  # Writes a wrapper env script and moves all files to the dst.
  #
  # @api public
  sig { params(dst: Pathname, env: T::Hash[T.any(String, Symbol), T.any(String, Pathname)]).void }
  def env_script_all_files(dst, env)
    dst.mkpath
    Pathname.glob("#{self}/*") do |file|
      next if file.directory?

      new_file = dst.join(file.basename)
      raise Errno::EEXIST, new_file.to_s if new_file.exist?

      dst.install(file)
      file.write_env_script(new_file, env)
    end
  end

  # Writes an exec script that invokes a Java jar.
  #
  # @api public
  sig {
    params(
      target_jar:   T.any(String, Pathname),
      script_name:  T.any(String, Pathname),
      java_opts:    String,
      java_version: T.nilable(String),
    ).returns(Integer)
  }
  def write_jar_script(target_jar, script_name, java_opts = "", java_version: nil)
    mkpath
    java_home = Language::Java.overridable_java_home_env(java_version)[:JAVA_HOME]
    (self/script_name).write <<~EOS
      #!/bin/bash
      export JAVA_HOME="#{java_home}"
      exec "${JAVA_HOME}/bin/java" #{java_opts} -jar "#{target_jar}" "$@"
    EOS
  end
end
