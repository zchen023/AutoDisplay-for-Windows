# Changelog

## 0.1.0-preview — 2026-12-15

First public-source package, derived from the personally tested v6 script.

- Add installation and removal scripts, pin DisplayConfig 6.1.0, and document credit and limitations.
- Remove the known laptop panel model and classify displays using exact WMI device matching; reject unknown connection technologies.
- Limit Duplicate-mode optimization to two active displays in this preview.
- Retain event-driven topology detection, external-first Clone policy, cached or estimated scale, independent Windows recommendations, dry run and local log rotation.
- Public changes require Windows runtime acceptance; no claim of new runtime tests is made.

## Private development history (summary)

- v1–v3: event-driven monitor detection, dry run, recommended resolution/scale, Duplicate-mode protection and error handling.
- v4–v5: external primary in Extend mode, first fixed external scale and then adaptive per-screen recommendations, policy at startup.
- v6: prioritize the external display's preferred mode in Duplicate mode, using cached Windows scaling or a physical-size heuristic. Repeated plug/unplug tests passed on the original one-external-monitor configuration.
