# typed: strict
# frozen_string_literal: true

module Readall
  # Load a cask file once per process, then re-evaluate it for the simulated
  # system rather than re-reading it for every OS and architecture.
  sig { params(file: Pathname).returns(Cask::Cask) }
  def self.load_cask(file)
    casks = cache[:casks] ||= {}
    if (cask = casks[file])
      ENV.clear_sensitive_environment_for_eval! { cask.refresh }
      cask
    else
      casks[file] = Cask::CaskLoader.from_tap_path(file)
    end
  end

  sig {
    params(
      tap: Tap, os_name: T.nilable(Symbol), arch: T.nilable(Symbol), files: T.nilable(T::Array[Pathname]),
    ).returns(T::Boolean)
  }
  def self.valid_casks?(tap, os_name: nil, arch: nil, files: nil)
    validating_linux = if os_name.nil?
      Homebrew::SimulateSystem.current_os == :linux
    else
      os_name == :linux
    end
    return true unless validating_linux

    os_and_arch = "Linux"
    if arch
      architecture = if arch == :intel
        "Intel x86_64"
      else
        "ARM64"
      end
      os_and_arch += " on #{architecture}"
    end

    success = T.let(true, T::Boolean)
    (files || tap.cask_files).each do |file|
      cask = if arch
        Homebrew::SimulateSystem.with(os: :macos, arch:) do
          loaded_cask = load_cask(file)
          loaded_cask if loaded_cask.supports_linux?
        end
      else
        Homebrew::SimulateSystem.with(os: :macos) do
          loaded_cask = load_cask(file)
          loaded_cask if loaded_cask.supports_linux?
        end
      end
      next unless cask

      check_linux_sha256 = lambda do
        cask.refresh
        arch_types = cask.depends_on.arch&.map { |cask_arch| cask_arch[:type] }
        # `depends_on arch:` excludes this architecture, so no Linux
        # checksum is expected for it.
        next true if arch_types&.exclude?(Homebrew::SimulateSystem.current_arch)

        !cask.sha256.nil?
      end
      linux_sha256_valid = if arch
        Homebrew::SimulateSystem.with(os: :linux, arch:, &check_linux_sha256)
      else
        Homebrew::SimulateSystem.with(os: :linux, &check_linux_sha256)
      end
      # No `sha256` matched Linux, so the cask cannot be downloaded there
      # despite not being marked macOS-only.
      next if linux_sha256_valid

      onoe "Invalid cask (#{os_and_arch}): #{file}"
      $stderr.puts "Missing Linux stanzas can leave Linux `sha256` as nil. " \
                   "Add `depends_on :macos` if this cask is macOS-only or " \
                   "`depends_on arch:` if it does not support this architecture."
      success = false
    rescue Interrupt
      raise
    # Handle all possible exceptions reading casks.
    rescue Exception => e # rubocop:disable Lint/RescueException
      onoe "Invalid cask (#{os_and_arch}): #{file}"
      $stderr.puts e
      success = false
    end
    success
  end
end
