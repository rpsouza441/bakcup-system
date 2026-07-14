# Project Instructions

This repository uses GSD planning artifacts under `.planning/`.

Before making major changes, read:

- `.planning/PROJECT.md`
- `.planning/ROADMAP.md`
- `.planning/REQUIREMENTS.md`
- `.planning/STATE.md`
- `.planning/codebase/V3_GAP_MAP.md`

Current project goal: evolve the existing Bash/systemd backup system into Backup System V3 with structured state, reliable Docker recovery, verified local and OneDrive artifacts, integrated reporting, controlled scheduling, and rollback-friendly deployment.

Prefer conservative changes that keep the existing backup system usable while V3 is built in phases. The highest safety priority is Docker recovery.

Use Bash/systemd patterns already present in the repo unless a phase plan explicitly introduces a new helper or structure. Keep secrets out of Git.

