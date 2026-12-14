---
last_review_date: "2026-11-10"
redirect_from:
  - /Common-Issues-for-Core-Contributors
---

# Common Issues for Maintainers

This page records maintainer-only recovery procedures that are not part of normal user troubleshooting.
Preserve local work and prefer a temporary clone or Git worktree when reproducing an older repository state.

## Bottle publication failed after the commits were created

If the formula commits are correct and only bottle publication failed:

1. Download and extract the bottle artifact from the failed workflow.
2. Change to the extracted artifact directory.
3. Run `brew pr-upload --no-commit` with the appropriate upload options.

`brew pr-pull` always operates on the canonical tap checkout, regardless of the current directory.
If it must be repeated from an earlier commit, first ensure that the canonical `homebrew/core` checkout has no uncommitted work, fetch its remote and create a backup branch at its current commit:

```sh
git -C "$(brew --repository homebrew/core)" status --short
git -C "$(brew --repository homebrew/core)" fetch origin
git -C "$(brew --repository homebrew/core)" branch pr-pull-recovery-backup
```

Reset the canonical checkout to the commit before the commits created by the failed `brew pr-pull`, then repeat the command with the original options:

```sh
git -C "$(brew --repository homebrew/core)" reset --hard COMMIT_SHA
brew pr-pull PULL_REQUEST
```

Add `--warn-on-upload-failure` only when bottles were partially uploaded and their checksums are known to match the existing `bottle do` block.

After publication succeeds, return the checkout to the remote default branch:

```sh
git -C "$(brew --repository homebrew/core)" reset --hard origin/HEAD
```

Delete the backup branch only after confirming that it is no longer needed.
Do not use this recovery procedure when the canonical checkout contains work that has not been committed or preserved elsewhere.

## Bottle publication rejected an attestation bundle

`brew pr-upload` fails with `has no valid attestation bundle!` when Homebrew's verifier rejects the attestation of a bottle it was asked to publish.
Nothing has been uploaded or committed at that point and installs are unaffected.

If a single run fails, check that its workflow ran from `main`, as a bottle signed from another branch is rejected.

If every publication fails, the bundles' form or Sigstore's keys have moved ahead of `brew`:

1. If an `actions/attest` update merged recently, revert it and follow [Updating the attestation action](BrewTestBot-For-Maintainers.md#updating-the-attestation-action).
2. Otherwise run the [Update Sigstore trusted root](https://github.com/Homebrew/brew/actions/workflows/sigstore-trusted-root.yml) workflow of Homebrew/brew, which also runs daily.
   If `Library/Homebrew/attestation/trusted_root.json` is stale it opens a pull request: merge that, wait for the `ghcr.io/homebrew/brew:main` image to be rebuilt and follow the rest of the [rotation policy](Homebrew-brew-Maintainer-Guide.md#rotation-policy).

## The attestation sweep failed

The daily [Attestation sweep](https://github.com/Homebrew/homebrew-core/actions/workflows/attestation-sweep.yml) of Homebrew/core runs `brew verify --tap=homebrew/core`.
It verifies the attestation of every bottle as an install does, without downloading the bottles, and checks that the JSON API names the bottle and the manifest of each that the tap and the registry do.
Only disabled formulae are left out, as nothing installs or rebottles them, and the run checks out the revision of Homebrew/core that the JSON API was generated from, so that nothing differs for being newer.
A failed run comments on the reporting issue and its summary lists what failed:

- Bottles of many formulae failed alike: the registry, `brew` or the bottles can be at fault, so read the errors before ruling the bottles out.
  Re-run the workflow and, if the [canary](Homebrew-brew-Maintainer-Guide.md#when-the-canary-fails) of Homebrew/brew fails too, follow its steps.
- A bottle has no attestation or one that does not verify: users who verify attestations cannot install it.
  Rebottle its formula with the `dispatch-rebottle.yml` workflow, which publishes its bottles again with an attestation for the systems that Homebrew still builds bottles for and drops its bottles for older systems.
- The JSON API names another bottle or manifest than the tap and the registry do, or has none for a bottle: installs from the API fetch what it names, which may hold no attestation or be gone from the registry.
  Open an issue at Homebrew/formulae.brew.sh, which generates the API.
- The JSON API was generated from another revision than the one checked out: the API was regenerated three times while the run read it.
  Re-run the workflow.

## Unfamiliar build failures

Do not add a permanent workaround based only on an old issue or an exact linker error string.
Reproduce the failure on a supported runner, inspect the compiler and linker invocation, then determine whether the problem comes from the formula, upstream or the runner image.

Document reusable findings in the relevant maintainer or formula-author guide instead of adding one-off historical errors to this page.

## Stale GitHub state

GitHub can sometimes appear to retain stale state, e.g. GitHub Pages deployments that report success without updating served content, or pull request auto-merge state that does not reflect the current checks and merge requirements.
Pushing a new commit to the affected branch is a possible mitigation.
Afterwards, verify that the affected feature behaves as expected, such as checking the served content or the pull request's auto-merge state.

Contact GitHub if the mitigation does not resolve the issue, or if it restores the expected behaviour but the issue may not already be known to them.
