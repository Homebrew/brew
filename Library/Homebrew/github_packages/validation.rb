# typed: strict
# frozen_string_literal: true

class GitHubPackages
  private

  sig {
    params(bundles: T::Array[String], digest: String, filename: Bottle::Filename, local_file: String,
           source_repo: T.nilable(String))
      .returns(String)
  }
  def verify_attestation(bundles, digest, filename, local_file, source_repo)
    require "attestation"

    puts "Verifying the attestation bundle for #{local_file}"
    # Homebrew/core is the only tap with a trust policy.
    repo = source_repo || Homebrew::Attestation::HOMEBREW_CORE_REPO
    Homebrew::Attestation.verify_bottle_bundles(bundles, digest, filename, repo).first
  rescue Homebrew::Attestation::InvalidAttestationError => e
    odie "#{local_file} has no valid attestation bundle!\n#{e.message}"
  end

  # The block is given the SHA-256 of the image index of an image whose upload is skipped as it is already uploaded.
  sig {
    params(
      user: String, token: String, skopeo: Pathname, _formula_full_name: String,
      bottle_hash: T::Hash[String, T.untyped], keep_old: T::Boolean, dry_run: T::Boolean, warn_on_error: T::Boolean,
      _already_uploaded: T.nilable(T.proc.params(index_sha256: String).void)
    ).returns(
      T.nilable([String, String, String, Version, Integer, String, String, String, T.nilable(String)]),
    )
  }
  def preupload_check(user, token, skopeo, _formula_full_name, bottle_hash, keep_old:, dry_run:, warn_on_error:,
                      &_already_uploaded)
    formula_name = bottle_hash["formula"]["name"]

    org, repo = image_owner_and_repository(bottle_hash)

    version = Version.new(bottle_hash["formula"]["pkg_version"])
    rebuild = bottle_hash["bottle"]["rebuild"].to_i
    version_rebuild = GitHubPackages.version_rebuild(version, rebuild)

    image_name = GitHubPackages.image_formula_name(formula_name)
    image_tag = GitHubPackages.image_version_rebuild(version_rebuild)
    root_url = GitHubPackages.root_url(org, repo, DOCKER_PREFIX)
    image_uri = "#{root_url}/#{image_name}:#{image_tag}"

    puts
    inspect_args = ["inspect", "--raw", image_uri.to_s]
    if dry_run
      puts "#{skopeo} #{inspect_args.join(" ")} --creds=#{user}:$HOMEBREW_GITHUB_PACKAGES_TOKEN"
    end
    if !dry_run || keep_old
      inspect_args << "--creds=#{user}:#{token}"
      inspect_result = system_command(skopeo, print_stderr: false, args: inspect_args)
      base_index = inspect_result.stdout if inspect_result.status.success?

      # Order here is important.
      if inspection_failed?(inspect_result)
        # We got an error and it was not about the tag or package being unknown.
        if warn_on_error
          opoo "#{image_uri} inspection returned an error, skipping upload.\n#{inspect_result.stderr}"
          return
        else
          odie "#{image_uri} inspection returned an error!\n#{inspect_result.stderr}"
        end
      elsif !keep_old && base_index
        # The tag already exists and we are not passing `--keep-old`.
        if warn_on_error
          opoo "#{image_uri} already exists, skipping upload."
          # A bottle block can only pin an image index that lists every bottle in it.
          all_listed = index_lists_bottles?(inspect_result, bottle_hash, version, rebuild)
          yield Digest::SHA256.hexdigest(base_index) if block_given? && all_listed
          return
        else
          odie "#{image_uri} already exists!"
        end
      end
    end

    [formula_name, org, repo, version, rebuild, version_rebuild, image_name, image_uri, base_index]
  end

  sig {
    params(inspect_result: SystemCommand::Result, bottle_hash: T::Hash[String, T.untyped], version: Version,
           rebuild: Integer)
      .returns(T::Boolean)
  }
  def index_lists_bottles?(inspect_result, bottle_hash, version, rebuild)
    listed = JSON.parse(inspect_result.stdout).fetch("manifests", []).map do |descriptor|
      descriptor.fetch("annotations", {}).values_at("org.opencontainers.image.ref.name",
                                                    "sh.brew.bottle.digest")
    end
    bottles = bottle_hash["bottle"]["tags"].map do |bottle_tag, tag_hash|
      [GitHubPackages.version_rebuild(version, rebuild, bottle_tag), tag_hash["sha256"]]
    end
    (bottles - listed).empty?
  end

  sig { params(inspect_result: SystemCommand::Result).returns(T::Boolean) }
  def inspection_failed?(inspect_result)
    !inspect_result.status.success? && !inspect_result.stderr.match?(/(name|manifest) unknown/)
  end

  sig { params(bottle_hash: T::Hash[String, T.untyped]).returns([String, String]) }
  def image_owner_and_repository(bottle_hash)
    _, org, repo, = *bottle_hash["bottle"]["root_url"].match(URL_REGEX)
    repo = "homebrew-#{repo}" unless repo.start_with?("homebrew-")
    [org, repo]
  end
end
