## Summary

<!-- Describe what this PR changes and why from a user perspective. -->

## Verification

- [ ] `python scripts/check.py contracts` passed
- [ ] `python scripts/check.py rust` passed (if Rust changed)
- [ ] `python scripts/check.py flutter` passed (if Flutter/Dart changed)
- [ ] Tested on real target platform/DE/WM: <!-- e.g. Windows 11 / Arch Hyprland / Niri / Debian Xfce / macOS -->

## Checklist

- [ ] Hand-written production files stay modular and within the 800-line limit.
- [ ] No telemetry, secrets, personal paths, or hardcoded plugin-ID branches added to host.
- [ ] User-facing text updated for localization (`en` / `zh` / plugin `i18n`) where applicable.
- [ ] Commits are signed off (`git commit -s`) under the repository license (`MPL-2.0` for `still`, `AGPL-3.0-only` + CLA for `still-cloud`).
