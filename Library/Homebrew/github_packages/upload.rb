# typed: strict
# frozen_string_literal: true

class GitHubPackages
  # Builds every image before uploading any. The block is given the SHA-256 of
  # each image index by formula name, which is what a bottle block's
  # `manifest_sha256` pins, so they can be committed before they are uploaded.
  # It is also given that of each image that is already uploaded, so was not built,
  # if it lists every bottle in `bottles_hash`.
  #
  # Given `attestation_bundles`, each a Sigstore bundle as JSON, every bottle
  # built into an image must have one that verifies as it would on install.
  # It is published as the `sh.brew.attestation` annotation of the bottle's
  # own manifest.
  sig {
    params(
      bottles_hash:        T::Hash[String, T.untyped],
      keep_old:            T::Boolean,
      dry_run:             T::Boolean,
      warn_on_error:       T::Boolean,
      attestation_bundles: T.nilable(T::Array[String]),
      _block:              T.nilable(
        T.proc.params(manifest_sha256s: T::Hash[String, String], uploaded_sha256s: T::Hash[String, String]).void,
      ),
    ).void
  }
  def upload_bottles(bottles_hash, keep_old:, dry_run:, warn_on_error:, attestation_bundles: nil, &_block)
    user = Homebrew::EnvConfig.github_packages_user
    token = Homebrew::EnvConfig.github_packages_token

    raise UsageError, "HOMEBREW_GITHUB_PACKAGES_USER is unset." if user.blank?
    raise UsageError, "HOMEBREW_GITHUB_PACKAGES_TOKEN is unset." if token.blank?

    skopeo = Utils::Executable.ensure!("skopeo", reason: "upload")

    require "json_schemer"

    load_schemas!

    # First, check and build them all so that we won't encounter an error in
    # the middle of uploading bottles.
    uploaded_sha256s = T.let({}, T::Hash[String, String])
    images = bottles_hash.to_h do |formula_full_name, bottle_hash|
      [formula_full_name,
       build_image(user, token, skopeo, formula_full_name, bottle_hash, keep_old:, dry_run:, warn_on_error:,
                   attestation_bundles:) { |index_sha256| uploaded_sha256s[formula_full_name] = index_sha256 }]
    end.compact

    yield images.transform_values(&:index_sha256), uploaded_sha256s if block_given?

    bottle_count = bottles_hash.count
    bottles_hash.each_with_index do |(formula_full_name, bottle_hash), index|
      # We run the preupload check again to prevent TOCTOU bugs. A bottle block may now
      # pin this image, so failing this check is an error and never only a warning.
      if (image = images[formula_full_name])
        if image.base_index_sha256
          # Publish the new manifests by digest before changing the shared tag.
          repository = image.uri.rpartition(":").first
          image.new_manifest_digests.each.with_index(1) do |digest, position|
            copy_image(user, token, skopeo, "oci:#{image.root}:@#{position}", "#{repository}@#{digest}",
                       multi_arch: "all", dry_run:)
          end
        end

        result = preupload_check(user, token, skopeo, formula_full_name, bottle_hash,
                                 keep_old:, dry_run:, warn_on_error: false)
        if result
          current_index = result.last
          current_digest = Digest::SHA256.hexdigest(current_index) if current_index
          odie "#{image.uri} changed while its image was being built!" if current_digest != image.base_index_sha256

          upload_image(user, token, skopeo, image, dry_run:)
        end
      end
      next if bottle_count < 3

      uploaded_count = index + 1
      remaining = bottle_count - uploaded_count
      ohai "Upload progress: #{uploaded_count} formula(e) uploaded, #{remaining} remaining"
    end
  end

  sig { params(user: String, token: String, skopeo: Pathname, image: Image, dry_run: T::Boolean).void }
  def upload_image(user, token, skopeo, image, dry_run:)
    source = "oci:#{image.root}"
    source += ":@0" if image.base_index_sha256
    copy_image(user, token, skopeo, source, image.uri, multi_arch: image.base_index_sha256 ? "index-only" : "all",
                                                       dry_run:)
    ohai "Uploaded to #{image.package_url}" unless dry_run
  end

  sig {
    params(user: String, token: String, skopeo: Pathname, source: String, destination: String,
           multi_arch: String, dry_run: T::Boolean).void
  }
  def copy_image(user, token, skopeo, source, destination, multi_arch:, dry_run:)
    puts
    args = ["copy", "--retry-times=3", "--format=oci", "--multi-arch=#{multi_arch}", "--preserve-digests",
            source, destination]
    if dry_run
      puts "#{skopeo} #{args.join(" ")} --dest-creds=#{user}:$HOMEBREW_GITHUB_PACKAGES_TOKEN"
    else
      args << "--dest-creds=#{user}:#{token}"
      retry_count = 0
      begin
        system_command!(skopeo, verbose: true, print_stdout: true, args:)
      rescue ErrorDuringExecution
        retry_count += 1
        odie "Cannot perform an upload to registry after retrying multiple times!" if retry_count >= 10
        Utils.exponential_backoff_sleep(retry_count)
        retry
      end
    end
  end
end
