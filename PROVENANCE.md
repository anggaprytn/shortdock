# Source provenance and licensing

## Source

The implementation was migrated from the local `Projects/ShortDock` workspace. That source directory had no Git history, so line-by-line authorship history cannot be independently reconstructed from commits. The repository contains a native Swift implementation and the build script; it does not bundle the vendor installer, vendor application, Mirabox SDK, OpenDeck, or AJAZZ implementation source.

The protocol notes refer to public Mirabox/AJAZZ documentation and community protocol research. Those references are listed in `README.md` and `PROTOCOL.md`; they were used as documentation, not as bundled code.

## Assets and private data

`Resources/ShortDock-Icon-Source.png` is the artwork supplied by the user for ShortDock. The icon representations in `Resources/` are derived from that artwork. No user profile files or shell commands are part of this repository. The connected device's serial number was removed from the migrated documentation; source code reads the serial dynamically only to describe the connected device in the app.

## License status

The original workspace did not contain a license file or an explicit license grant. No license has been added here. Until the owner chooses one, the repository does not grant third parties permission to redistribute or reuse its source or assets. GitHub visibility alone is not a license.
