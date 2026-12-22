# Local signing and Accessibility

Ad-hoc signing (`codesign --sign -`) identifies each build by its code hash. Recompiling changes that identity, so macOS can invalidate the previous Accessibility grant. Replacing files at the same path does not fix it.

Use the same signing certificate, bundle identifier, and Applications location for every local build. `scripts/dev.sh` automatically uses a valid identity named **Mochi Local Development**, or accepts `MOCHI_SIGN_IDENTITY` for an Apple Development/Developer ID identity. It prints a warning when falling back to ad-hoc signing.

If you have no Apple signing identity, create a local one once in Keychain Access: Certificate Assistant → Create a Certificate. Name it **Mochi Local Development**, choose **Self Signed Root** and **Code Signing**, and store it in your login keychain. If needed, set trust for **Code Signing only** in that certificate's Trust settings. Do not grant unrelated SSL/system trust. Verify that `security find-identity -v -p codesigning` lists it. Keep its private key in Keychain; never commit or distribute it.

Build and install again, then re-enable Mochi in System Settings → Privacy & Security → Accessibility once for the new identity. Subsequent builds signed with that same identity should retain access. Changing to a different signing certificate, an ad-hoc build, or a public release may require a new grant. Mochi never edits the TCC database or grants itself Accessibility access.

This certificate is for local development, not public distribution or notarization. Public releases need the stable Developer ID identity described in RELEASING.md.

`scripts/test.sh` builds unsigned, so tests need no certificate. Set `MOCHI_TEST_SIGNED=1` to sign them with an Apple Development certificate from the project's team.
