# xld

A deterministic native link editor implemented in XSH, with a path to a crabc-hosted and crabc-targeting Laputa toolchain. Tier 2 experimental hillclimb; Tier 1 only after explicit graduation. No production linker replacement yet.

**North star:** own the link step as a typed, inspectable computation, not merely another executable on PATH. Retain compiler-driver interoperability while allowing XSH/buildlib to call the same engine directly. Independent of mold at runtime; mold 3.1.0 is the pinned MIT-licensed donor and primary reference, not a backend.

## Start here

- [Agent contract](AGENTS.md)
- [Roadmap and architecture](docs/roadmap.md)
- [Hillclimb and qualification](docs/hillclimb.md)
- [Source pins](sources.lock.json)

Initial scope: little-endian ELF64 amd64 and arm64, Linux musl first, then explicitly qualified crabc sysroots; macOS arm64 development and ELF cross-linking. Native Mach-O arm64 is a later independent track. Static PIE is the first fleet product, not the only eventual output. crabc retains the dynamic loader and CRT; xld is a build-time linker.

Status: B0 bootstrap in progress (tool pins, donor manifest, typed ID contracts); no linker implementation, compatibility, performance, or crabc support claimed. Do not install as the default linker.

Linux host: `threadripper` (Alpine x86_64) is the host for all Linux progress; macOS arm64 is the local development host. Tool pins: [conformance/tool-lock.json](conformance/tool-lock.json).

Setup: `make setup` fetches the digest-pinned xsh/xsht pair and the donor mold; `make check` runs xsht check, xsht test and the manifest check; `make controls` proves the manifest check rejects tampering.

Oracle: `make oracle` on the Linux host replays the committed donor-mold records in conformance/oracle and proves a tampered record is rejected (donor binary built with cargo into .work/donor-target).
