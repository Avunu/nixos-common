"""test-key.py NAME: the throwaway SSH key NAME for tests/host-secrets.nix, on stdout.

Derived from its name, so that the public halves beside this file can be committed and no
private key has to be.
"""

import hashlib
import sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import (
    Encoding,
    NoEncryption,
    PrivateFormat,
)

seed = hashlib.sha256(f"nixos-common test key {sys.argv[1]}".encode()).digest()
key = Ed25519PrivateKey.from_private_bytes(seed)
pem = key.private_bytes(Encoding.PEM, PrivateFormat.OpenSSH, NoEncryption())
sys.stdout.write(pem.decode())
