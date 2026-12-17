# typed: strict
# frozen_string_literal: true

module SystemConfig
  sig { returns(Version) }
  def self.clang
    @clang ||= if DevelopmentTools.installed?
      DevelopmentTools.clang_version
    else
      Version::NULL
    end
  end

  sig { returns(Version) }
  def self.clang_build
    @clang_build ||= if DevelopmentTools.installed?
      DevelopmentTools.clang_build_version
    else
      Version::NULL
    end
  end

  sig { returns(GitRepository) }
  def self.homebrew_repo
    GitRepository.new(HOMEBREW_REPOSITORY)
  end

  sig { returns([T.nilable(String), T.nilable(String), T.nilable(String)]) }
  def self.homebrew_head_info
    @homebrew_head_info ||= T.let(
      homebrew_repo.head_info,
      T.nilable([T.nilable(String), T.nilable(String), T.nilable(String)]),
    )
  end

  sig { returns(String) }
  def self.branch
    homebrew_head_info[2] || "(none)"
  end

  sig { returns(String) }
  def self.head
    homebrew_head_info[0] || "(none)"
  end

  sig { returns(String) }
  def self.last_commit
    homebrew_head_info[1] || "never"
  end

  sig { returns(String) }
  def self.origin
    homebrew_repo.origin_url || "(none)"
  end

  sig { returns(String) }
  def self.describe_clang
    return "N/A" if clang.null?

    if clang_build.null?
      clang.to_s
    else
      "#{clang} build #{clang_build}"
    end
  end

  sig { returns(String) }
  def self.describe_homebrew_ruby
    "#{RUBY_VERSION} => #{RUBY_PATH}"
  end

  sig { returns(T.nilable(String)) }
  def self.hardware
    return if Hardware::CPU.type == :dunno

    "CPU: #{Hardware.cores_as_words}-core #{Hardware::CPU.bits}-bit #{Hardware::CPU.family}"
  end

  sig { returns(String) }
  def self.kernel
    Utils.popen_read_text("uname", "-m", err: :err).chomp
  end

  sig { returns(T.nilable(String)) }
  def self.windows_version; end

  sig { returns(String) }
  def self.describe_git
    return "N/A" unless Utils::Git.available?

    "#{Utils::Git.version} => #{Utils::Git.path}"
  end

  sig { returns(String) }
  def self.describe_curl
    out = system_command(Utils::Curl.curl_executable, args: ["--version"], verbose: false).stdout

    match_data = /^curl (?<curl_version>[\d.]+)/.match(out)
    if match_data
      "#{match_data[:curl_version]} => #{Utils::Curl.curl_path}"
    else
      "N/A"
    end
  end

  sig { params(out: T.any(File, StringIO, IO)).void }
  def self.host_software_config(out = $stdout)
    out.puts "Clang: #{describe_clang}"
    out.puts "Git: #{describe_git}"
    out.puts "Curl: #{describe_curl}"
  end

  sig { params(out: T.any(File, StringIO, IO)).void }
  def self.hardware_config(out = $stdout)
    hardware = self.hardware
    out.puts hardware if hardware
  end
end
