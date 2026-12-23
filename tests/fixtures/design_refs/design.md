# Fixture design doc: lines are numbered, the expected offenders are on lines 7 and 8
Good: `docs/real.md`, `docs/real.md:12`, `docs/real.md#anchor`, `scripts/*.gd`, `Widget.child`, `Widget.power`,
`Widget.make()`, `Widget.ping(x)`, `Widget.LIMIT`, `Widget.popped`, `Widget.EXTRACTED`, `Widget.BIG`,
`Widget.Outcome`, `ThemeDB.fallback_font` (engine class, ignored), `Widget.old_member` (allowlisted).
Padding line.
Padding line.
Bad path: `docs/missing.md`
Bad member: `Widget.nope`
