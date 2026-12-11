#!/usr/bin/env python3
"""Update the Sigstore trusted root that bottle attestations are verified against.

TUF authenticates it from `root.json`, the root of trust pinned beside this script.
"""

import shutil
import sys
import tempfile
from pathlib import Path

from tuf.ngclient import Updater

REPOSITORY_URL = "https://tuf-repo-cdn.sigstore.dev"

directory = Path(__file__).parent
tuf_root = directory / "root.json"
with tempfile.TemporaryDirectory() as cache:
    updater = Updater(
        metadata_dir=cache,
        metadata_base_url=REPOSITORY_URL,
        target_dir=cache,
        target_base_url=f"{REPOSITORY_URL}/targets",
        bootstrap=tuf_root.read_bytes(),
    )
    updater.refresh()
    trusted_root = updater.get_targetinfo("trusted_root.json")
    if trusted_root is None:
        sys.exit("Sigstore's TUF repository has no trusted_root.json!")
    shutil.copyfile(updater.download_target(trusted_root), directory.parent / "trusted_root.json")
    # Each root of trust signs the next, so the newest is pinned for the next run.
    shutil.copyfile(Path(cache) / "root.json", tuf_root)
