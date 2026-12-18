# Computer Use Fleet — Signed Release Binaries

Public binary-only release channel for **Computer Use Fleet** (Windows x64).

Every release contains:
- leet-bundle-vX.Y.Z.zip — compressed single-file computer-use-mcp.exe, computer-use-fleet.exe, and Chrome extension assets.
- latest.json — release manifest signed with the pinned ECDSA P-256 release key and SHA-256 file checksums.

Source code is private. Fleet clients verify the pinned ECDSA P-256 signature and SHA-256 hashes before applying any update.