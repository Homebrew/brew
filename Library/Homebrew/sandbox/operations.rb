# typed: strict
# frozen_string_literal: true

class Sandbox
  sig {
    params(
      args:                 T.any(String, Pathname),
      step:                 String,
      warn_without_sandbox: T::Boolean,
      retain_tmp:           T::Boolean,
      debug:                T::Boolean,
      _block:               T.proc.params(sandbox: Sandbox).void,
    ).void
  }
  def self.run_or_fork(*args, step:, warn_without_sandbox: true, retain_tmp: false, debug: false, &_block)
    if use_for?(step, warn_without_sandbox:)
      sandbox = new
      yield sandbox
      sandbox.run(*args, retain_tmp:, debug:)
    else
      Utils.safe_fork { exec(*args) }
    end
  end

  sig { returns(T::Boolean) }
  def self.isolate_operation? = use_for?("processing downloaded files")

  # The child accepts structured arguments and returns JSON, never Ruby objects.
  sig {
    params(action: String, payload: String, read_paths: T::Array[Pathname], write_paths: T::Array[Pathname],
           temporary_directory: Pathname).returns(String)
  }
  def self.operation(action, payload, read_paths: [], write_paths: [], temporary_directory: HOMEBREW_TEMP)
    sandbox = for_operation(read_paths:, write_paths:)
    command = ruby_command("sandbox_operation.rb", action)
    sandbox.capture(
      command.fetch(0),
      args:                command.drop(1),
      input:               payload,
      env:                 { "HOMEBREW_BOOTSNAP_READONLY" => "1" },
      temporary_directory:,
    ).stdout
  end

  # Launch Homebrew's worker scripts with the same Ruby and library paths.
  sig { params(file: String, args: T.any(String, Pathname)).returns(T::Array[T.any(String, Pathname)]) }
  def self.ruby_command(file, *args)
    [*HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
     "--", HOMEBREW_LIBRARY_PATH/file, *args]
  end

  sig {
    params(read_paths: T::Array[Pathname], write_paths: T::Array[Pathname], network_access: T::Boolean,
           home_read_exception: T.nilable(Symbol)).returns(Sandbox)
  }
  def self.for_operation(read_paths: [], write_paths: [], network_access: false, home_read_exception: nil)
    new.tap do |sandbox|
      sandbox.deny_read_home(except: home_read_exception)
      sandbox.deny_all_network unless network_access
      sandbox.allow_network(path: "/", type: :subpath) if network_access && home_read_exception == :git
      (read_paths | write_paths).each { |path| sandbox.allow_read(path:, type: :subpath) }
      write_paths.each { |path| sandbox.allow_write_path(path) }
      sandbox.deny_write_homebrew_repository
    end
  end

  sig {
    params(
      executable: T.any(String, Pathname), args: T::Array[T.any(String, Integer, Float, Pathname)],
      read_paths: T::Array[Pathname], write_paths: T::Array[Pathname],
      env: T::Hash[String, T.nilable(T.any(String, T::Boolean, PATH))], input: T.any(String, T::Array[String]),
      must_succeed: T::Boolean, print_stdout: T::Boolean, print_stderr: T::Boolean,
      chdir: T.nilable(T.any(String, Pathname))
    ).returns(SystemCommand::Result)
  }
  def self.capture(executable, args: [], read_paths: [], write_paths: [], env: {}, input: [],
                   must_succeed: true, print_stdout: false, print_stderr: true, chdir: nil)
    if isolate_operation?
      for_operation(read_paths:, write_paths:).capture(executable, args:, env:, input:, must_succeed:,
                                                      print_stdout:, print_stderr:, chdir:)
    else
      SystemCommand.run(executable, args:, env:, input:, must_succeed:, print_stdout:, print_stderr:, chdir:)
    end
  end

  # Preserve `bin/brew` even on platforms that can restrict writes within `bin`.
  sig { params(block: T.proc.void).void }
  def self.with_preserved_brew_file(&block)
    brew_file = HOMEBREW_PREFIX/"bin/brew"
    return yield if full_write_isolation? && !brew_file.exist? && !brew_file.symlink?

    File.open(brew_file.dirname) do |brew_directory|
      brew_directory_mode = brew_directory.stat.mode & 07777
      symlink = brew_file.symlink?
      contents = (symlink ? brew_file.readlink : brew_file.binread).to_s
      brew_file_mode = brew_file.lstat.mode & 07777

      begin
        yield
      ensure
        brew_directory.chmod brew_directory_mode if (brew_directory.stat.mode & 07777) != brew_directory_mode
        if symlink && (!brew_file.symlink? || brew_file.readlink.to_s != contents)
          FileUtils.rm_rf brew_file
          brew_file.make_symlink contents
        elsif !symlink && (brew_file.symlink? || !brew_file.file? || brew_file.binread != contents ||
                           (brew_file.lstat.mode & 07777) != brew_file_mode)
          FileUtils.rm_rf brew_file
          brew_file.atomic_write contents
          brew_file.chmod brew_file_mode
        end
      end
    end
  end
end
