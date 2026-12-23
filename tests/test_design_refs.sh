#!/usr/bin/env bash
# Drift check for docs/design.md (#502): every backticked repo path must exist, and every backticked
# `ClassName.member` whose class_name lives under scripts/ must name a real member of that class's file.
#   bash tests/test_design_refs.sh [design-file [repo-root]]     (defaults: docs/design.md, the repo root)
# Paths: prefixes scripts/ scenes/ tests/ tools/ docs/ assets/; globs (*) skipped; `:123` and `#anchor` suffixes ignored.
# Members: func/var/const/signal/enum declarations, with any leading @annotation(...) tokens and/or `static`,
#   plus enum values (any identifier inside an `enum ... { }` body in the file); `member()` / `member(args)` allowed.
# Prints each offender with its design.md line number; exit 1 on any, 0 when clean.
# It first self-tests against tests/fixtures/design_refs/ (must flag exactly the planted bad path and bad member and
# accept everything else), so a broken scanner cannot pass vacuously.
# Only bash, grep, sed (portable to macOS BSD tools and Git Bash). No temp files.

here=$(cd "$(dirname "$0")/.." && pwd) || exit 1

# Deliberate mentions of things that no longer exist (design history), as " Class.member " entries.
#  - Raid.result_detail: the history note says the old Raid.result_detail() was replaced; it is meant to be gone.
#  - Widget.old_member: used by the fixture self-test.
allow=" Raid.result_detail Widget.old_member "

# check <design-file> <repo-root>: prints "FAIL: <doc>:<line>: <what>" per offender
check() {
  local doc=$1 root=$2 classes hit line p r cls mem file decl body
  cd "$root" || return 1
  classes=$(grep -rE '^class_name[[:space:]]+[A-Za-z_0-9]+' scripts --include='*.gd' 2>/dev/null |
    sed -E 's/^([^:]*):class_name[[:space:]]+([A-Za-z_0-9]+).*/\2 \1/')

  grep -noE '`(scripts|scenes|tests|tools|docs|assets)/[^`]*`' "$doc" | while IFS= read -r hit; do
    line=${hit%%:*}; p=${hit#*:}; p=${p#\`}; p=${p%\`}
    case "$p" in *'*'*) continue ;; esac
    p=${p%%#*}
    p=$(printf '%s\n' "$p" | sed -E 's/:[0-9]+(-[0-9]+)?$//')
    [ -e "$p" ] || echo "FAIL: $doc:$line: path \`$p\` does not exist"
  done

  grep -noE '`[A-Z][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*(\([^`]*\))?`' "$doc" | while IFS= read -r hit; do
    line=${hit%%:*}; r=${hit#*:}; r=${r#\`}; r=${r%\`}
    r=${r%%(*}
    cls=${r%%.*}; mem=${r#*.}
    case "$allow" in *" $cls.$mem "*) continue ;; esac
    file=$(printf '%s\n' "$classes" | sed -n "s|^$cls \(.*\)\$|\1|p" | head -1)
    [ -n "$file" ] || continue # not a script class (engine class, autoload, etc.)
    decl="^[[:space:]]*(@[A-Za-z_]+(\\([^)]*\\))?[[:space:]]+)*(static[[:space:]]+)?(func|var|const|signal|enum)[[:space:]]+$mem([^A-Za-z_0-9]|\$)"
    grep -qE "$decl" "$file" && continue
    # enum values: join the file to one line, take each enum body, look for the identifier as a whole word
    body=$(sed -e ':a' -e 'N' -e '$!ba' -e 's/\n/ /g' "$file" | grep -oE 'enum[^{]*\{[^}]*\}')
    printf '%s\n' "$body" | grep -qE "[^A-Za-z_0-9]$mem([^A-Za-z_0-9]|\$)" && continue
    echo "FAIL: $doc:$line: \`$cls.$mem\` not declared in $file"
  done
}

# Self-test: the fixture must yield exactly the two planted offenders (lines 7 and 8).
fx="$here/tests/fixtures/design_refs"
# The fixture's widget.gd declares class_name Widget; the .gdignore keeps Godot from registering it as a global class.
if [ ! -f "$fx/.gdignore" ]; then
  echo "FAIL: tests/fixtures/design_refs/.gdignore is missing (Godot would register the fixture's class_name Widget)"
  exit 1
fi
got=$(check design.md "$fx")
want="FAIL: design.md:7: path \`docs/missing.md\` does not exist
FAIL: design.md:8: \`Widget.nope\` not declared in scripts/widget.gd"
if [ "$got" != "$want" ]; then
  echo "FAIL: design-refs self-test (the scanner no longer behaves as expected on tests/fixtures/design_refs)"
  echo "--- expected"; echo "$want"; echo "--- got"; echo "$got"
  exit 1
fi

doc=${1:-docs/design.md}
root=${2:-$here}
[ -f "$root/$doc" ] || [ -f "$doc" ] || { echo "FAIL: $doc not found"; exit 1; }
case "$doc" in /*) ;; *) [ -f "$doc" ] && doc=$(cd "$(dirname "$doc")" && pwd)/$(basename "$doc") ;; esac
out=$(check "$doc" "$root")
if [ -n "$out" ]; then
  echo "$out"; echo "FAIL: design.md has stale references"; exit 1
fi
echo "PASS: design.md references are all current (self-test ok)"
exit 0
