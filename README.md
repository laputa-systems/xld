# xld

A deterministic native link editor written in XSH, with a path to a crabc-hosted and crabc-targeting Laputa toolchain. Experimental, Tier 2. Do not use it as a default linker.

The link step is a typed, inspectable computation that buildlib can call in process, and also a program that compiler drivers can run. mold 3.1.0 (MIT) is the pinned donor and reference. xld never runs it.

Scope: little-endian ELF64 for amd64 and arm64, with musl first and explicitly qualified crabc sysroots later. crabc keeps the loader and the CRT.

Status: a minimal static linker. It links small freestanding programs and refuses what it does not implement. `make status` prints the recorded score; nothing is claimed beyond it.

## Use

Needs git, make, curl and docker.

```
make setup      # pinned xsh, xsht and donor source, into .work/
make check      # ledger, types, native tests, purity
make score      # every case this host can judge, in the lab container
```

Open work is in [work/tickets/](work/tickets/).

## Read

- [Working on a unit](docs/hillclimb.md)
- [Architecture](docs/architecture.md)
- [Coordinating](docs/coordinating.md)
- [Roadmap](docs/roadmap.md)
- [Qualification, performance and rollout](docs/qualification.md)
- [Agent contract](AGENTS.md)
