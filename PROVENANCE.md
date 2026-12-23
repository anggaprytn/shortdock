# Source provenance and licensing

## Source

The repository was migrated from the local `Projects/ShortDock` workspace. At migration, 20 tracked source, resource, and build files matched that workspace byte for byte. The README and protocol notes were edited during migration to remove private device details and clarify behavior; the ignore rules and this document were added.

The original workspace had no Git history, so line-by-line authorship cannot be reconstructed independently. The current implementation uses Apple frameworks only and has no package-manager or third-party runtime dependencies. Public Mirabox/AJAZZ and community protocol references inform the documented device facts; no vendor code, SDK, installer, or third-party implementation source is included.

## Assets and private data

`Resources/ShortDock-Icon-Source.png` is artwork supplied by the project owner; the app icon representations are derived from it. No user profiles, configured shell commands, device serials, raw HID reports, profiler traces, or generated diagnostic logs are included.

The HID probe utility was removed from the working tree and all local Git history before release preparation. The remaining `Tools/verify-stage2.sh` and `Tests/Stage2Checks.swift` are automated reliability checks used by CI.

## License

The project owner selected MIT for the project source and supplied artwork. The included source and assets were reviewed for third-party license conflicts; none were found. Protocol references remain attribution links in the README and protocol notes, not bundled code or assets.
