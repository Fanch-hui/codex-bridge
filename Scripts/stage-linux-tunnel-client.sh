#!/usr/bin/env bash
set -euo pipefail

architecture="$1"
destination="$2"
version=0.0.23
case "$architecture" in
  x64)
    upstream_architecture=amd64
    expected=efec9415c4a565f569d93cb535782428bf53d0ec9566afbb80a352e8525c192f
    binary_digest=6e70d8b256390aa4b7382a5a621eb48450e96606700c43e1afa438539c8dd906
    licenses_digest=5ac2c4358c4c7c24a86e7867b941f94fbe02925af27f50bf83320f2535a3a042
    sbom_digest=90c26aa380cc91d9ad46b475552d92ea4a8bb8c3633ed3c26c4bfc534e1e7962
    machine=62 ;;
  arm64)
    upstream_architecture=arm64
    expected=eb2613d8d6dbcfdb6ed1babf9e7cedb031a4294e9ebddeead74b59621a06787a
    binary_digest=e1377314e2488f8a51a5a27243f380164c2b92a40e1ae34e1f1a9b4908c4ff49
    licenses_digest=1ce4e8c899c7fcc330f95a59936b2fbcf0b8f3a0dc880e1485fe20eec82fe00b
    sbom_digest=01ae8048b7eb7750fcd5446c9a3b7e345ad2a86baed59b73fa7bee90e4912e37
    machine=183 ;;
  *) echo "Architecture must be x64 or arm64." >&2; exit 1 ;;
esac
temporary="$(mktemp -d)"
trap 'rm -rf -- "$temporary"' EXIT
archive="tunnel-client-v$version-linux-$upstream_architecture.zip"
curl --fail --location --retry 3 --proto '=https' --proto-redir '=https' \
  "https://github.com/openai/tunnel-client/releases/download/v$version/$archive" \
  --output "$temporary/helper.zip"
printf '%s  %s\n' "$expected" "$temporary/helper.zip" | sha256sum --check
mkdir -p "$destination"
python3 - "$temporary/helper.zip" "$destination" "$machine" "$archive" \
  "$binary_digest" "$licenses_digest" "$sbom_digest" <<'PYTHON'
from pathlib import Path
import hashlib
import stat
import struct
import sys
import zipfile

archive_path, destination, machine, archive_name, binary_hash, licenses_hash, sbom_hash = sys.argv[1:]
archive_base = archive_name.removesuffix('.zip')
members = {
    'LICENSE': ('LICENSE', 'f4c1d7ba32ef5bcf5cf03e2eefec5825ebafedf50fa330a36700a49c605c1ef4'),
    'NOTICE': ('NOTICE', '1364c020d86ecf948b78b7c655175032068203d13aece70fb0bfe112d7802dc2'),
    'THIRD-PARTY-LICENSES.txt': (archive_base + '-licenses.txt', licenses_hash),
    'SBOM.spdx.json': (archive_base + '.spdx.json', sbom_hash),
}
with zipfile.ZipFile(archive_path) as archive:
    expected = {'tunnel-client', 'cloudflared', 'cloudflared-manifest.json'} | {
        name for name, _ in members.values()
    }
    entries = archive.infolist()
    if len(entries) != len(expected) or {entry.filename for entry in entries} != expected:
        raise SystemExit('Unexpected Tunnel helper archive members')
    if any(not stat.S_ISREG(entry.external_attr >> 16) for entry in entries):
        raise SystemExit('Tunnel helper archive contains an irregular member')
    binary = archive.read('tunnel-client')
    if hashlib.sha256(binary).hexdigest() != binary_hash:
        raise SystemExit('Tunnel helper binary SHA-256 mismatch')
    if binary[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', binary, 18)[0] != int(machine):
        raise SystemExit('Tunnel helper ELF architecture mismatch')
    attribution = {}
    for output, (name, digest) in members.items():
        data = archive.read(name)
        if hashlib.sha256(data).hexdigest() != digest:
            raise SystemExit('Tunnel helper attribution SHA-256 mismatch: ' + output)
        attribution[output] = data
root = Path(destination)
(root / 'tunnel-client').write_bytes(binary)
(root / 'TunnelClient').mkdir(exist_ok=True)
for name, data in attribution.items():
    (root / 'TunnelClient' / name).write_bytes(data)
PYTHON
chmod 755 "$destination/tunnel-client"
sha256sum "$destination/tunnel-client" | cut -d ' ' -f 1 > "$destination/tunnel-client.sha256"
"$destination/tunnel-client" --version
