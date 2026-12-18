#!/usr/bin/env bash
# tests/run.sh: two suites.
#
# 1. audit.sh scoring against three known repo states (empty, partial, fully-scaffolded).
#    Guards against audit-scoring regressions; see #9. These fixtures are built at run
#    time via demo/scaffold.sh rather than committed, so they never drift from what
#    templates/ actually produces.
#
# 2. detect-stack.sh detection against the committed shapes in tests/fixtures/. Those
#    ARE committed, because they encode the input shapes under test; see #16.

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURES="$ROOT/tests/fixtures"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAILURES=0
PASS_SYMBOL="✓"
FAIL_SYMBOL="✗"

# The denominator is read out of audit.sh's own output, never hardcoded. Baking "/16" into
# the sed made every assertion here fail with a confusing "got /16" the moment a new
# scored check was added to audit.sh, because the pattern stopped matching and returned
# empty. Parsed, a new check produces one clear failure per fixture with a real number.
score_line_of() {  # score_line_of <dir> -> "<score>/<total>", or empty when unparseable
  bash "$ROOT/scripts/audit.sh" "$1" 2>&1 \
    | sed -n 's#.*Score: \([0-9]\{1,\}\)/\([0-9]\{1,\}\).*#\1/\2#p' | head -1
}

MAX_SCORE=""  # audit.sh's current denominator, resolved once from a real run below

assert_score() {  # assert_score <label> <dir> <expected>
  local label="$1" dir="$2" expected="$3" line actual total
  line="$(score_line_of "$dir")"
  if [ -z "$line" ]; then
    echo "  FAIL  $label: could not parse a 'Score: N/M' line out of audit.sh's output"
    FAILURES=$((FAILURES + 1))
    return
  fi
  actual="${line%%/*}"
  total="${line##*/}"

  # Every fixture must be scored against the same denominator; a mismatch means audit.sh
  # produced different totals for different repo shapes, which the expectations here
  # (absolute scores) quietly assume cannot happen.
  if [ -z "$MAX_SCORE" ]; then
    MAX_SCORE="$total"
  elif [ "$total" != "$MAX_SCORE" ]; then
    echo "  FAIL  $label: denominator changed between fixtures ($MAX_SCORE then $total)"
    FAILURES=$((FAILURES + 1))
    return
  fi

  if [ "$actual" = "$expected" ]; then
    echo "  PASS  $label: $actual/$total"
  else
    echo "  FAIL  $label: expected $expected/$total, got $actual/$total"
    FAILURES=$((FAILURES + 1))
  fi
}

# The fully-scaffolded fixtures are asserted as "everything audit.sh scores", not as a
# literal 16, so adding a scored check that apply.sh already satisfies does not need a
# test edit; adding one it does NOT satisfy still fails, which is the point.
assert_full_score() {  # assert_full_score <label> <dir>
  local label="$1" dir="$2" line
  line="$(score_line_of "$dir")"
  if [ -z "$line" ]; then
    echo "  FAIL  $label: could not parse a 'Score: N/M' line out of audit.sh's output"
    FAILURES=$((FAILURES + 1))
    return
  fi
  assert_score "$label" "$dir" "${line##*/}"
}

assert_audit_line() {  # assert_audit_line <label> <dir> <expected text>
  local label="$1" dir="$2" expected="$3" output
  output="$(bash "$ROOT/scripts/audit.sh" "$dir" 2>&1)"
  if grep -Fq "$expected" <<<"$output"; then
    echo "  PASS  $label"
  else
    echo "  FAIL  $label: missing '$expected'"
    FAILURES=$((FAILURES + 1))
  fi
}

echo "── audit.sh scoring ──"

# --- empty: bare fixture, README only ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/empty" >/dev/null
assert_score "empty fixture" "$TMP/empty" 1

# --- partial: README + LICENSE only ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/partial" >/dev/null
cp "$ROOT/templates/LICENSE-apache.txt" "$TMP/partial/LICENSE"
assert_score "partial fixture" "$TMP/partial" 2

# --- README media: comments and fenced examples are not rendered content ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/non-rendered-media" >/dev/null
cat > "$TMP/non-rendered-media/README.md" <<'EOF'
# Project

<!-- A demo GIF is still TODO.
![Demo](docs/media/demo.gif)
-->

```markdown
![Screenshot](docs/media/screenshot.png)
[![CI](https://img.shields.io/badge/build-passing.svg)](https://example.com)
```
EOF
assert_audit_line "HTML comments/fences do not count as media" "$TMP/non-rendered-media" \
  "$FAIL_SYMBOL  README missing demo GIF or screenshot"
assert_audit_line "scored badge failure uses the failure marker" "$TMP/non-rendered-media" \
  "$FAIL_SYMBOL  README missing build/license badges"

# --- README media: rendered image and provider-agnostic linked badge shapes ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/rendered-image" >/dev/null
cat > "$TMP/rendered-image/README.md" <<'EOF'
# Project

![Walkthrough](docs/media/walkthrough.gif)
EOF
assert_audit_line "rendered Markdown image counts" "$TMP/rendered-image" \
  "$PASS_SYMBOL  README references a demo/screenshot"

bash "$ROOT/demo/scaffold.sh" init "$TMP/rendered-html-image" >/dev/null
cat > "$TMP/rendered-html-image/README.md" <<'EOF'
# Project

<img src="docs/media/walkthrough.webp" alt="Product walkthrough">
EOF
assert_audit_line "rendered HTML image counts" "$TMP/rendered-html-image" \
  "$PASS_SYMBOL  README references a demo/screenshot"

bash "$ROOT/demo/scaffold.sh" init "$TMP/linked-badge" >/dev/null
cat > "$TMP/linked-badge/README.md" <<'EOF'
# Project

[![Contributors](https://contrib.rocks/image?repo=example/project)](https://github.com/example/project/graphs/contributors)
EOF
assert_audit_line "provider-agnostic linked image counts as badge" "$TMP/linked-badge" \
  "$PASS_SYMBOL  README has badges"

# --- CI check must judge what a workflow DOES, not that a .yml exists (#49) ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/triage-only" >/dev/null
mkdir -p "$TMP/triage-only/.github/workflows"
cat > "$TMP/triage-only/.github/workflows/stale.yml" <<'EOF'
name: Stale
on:
  schedule:
    - cron: "0 3 * * *"
jobs:
  stale:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/stale@v9
        with:
          days-before-stale: 90
EOF
assert_audit_line "triage-only workflow does not count as CI (#49)" "$TMP/triage-only" \
  "$FAIL_SYMBOL  CI workflow (test/build/lint)"
assert_audit_line "and says why, rather than just failing" "$TMP/triage-only" \
  "none runs a build, test, or lint step"

# The same repo with one workflow that actually runs a test command does score it.
bash "$ROOT/demo/scaffold.sh" init "$TMP/real-ci" >/dev/null
mkdir -p "$TMP/real-ci/.github/workflows"
cat > "$TMP/real-ci/.github/workflows/verify.yml" <<'EOF'
name: Verify
on: [push]
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
      - run: |
          npm ci
          npm test
EOF
assert_audit_line "a workflow with a real test step counts as CI (#49)" "$TMP/real-ci" \
  "$PASS_SYMBOL  CI workflow (test/build/lint)"

# --- Optional section: the site block is suppressed where there is no site (#51) ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/no-site" >/dev/null
assert_audit_line "site files are skipped for a repo with no site (#51)" "$TMP/no-site" \
  "Site files: skipped, no site framework detected"

# --- full: complete scaffold ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/full" >/dev/null
bash "$ROOT/demo/scaffold.sh" apply "$TMP/full" >/dev/null
assert_full_score "full fixture" "$TMP/full"

# --- full, feature template under a project-specific name (e.g. Components'
#     new_component.yml). Regression guard for #31: check_any must not hardcode
#     feature_request.{yml,md} and miss an equivalent template under another name. ---
bash "$ROOT/demo/scaffold.sh" init "$TMP/full-renamed" >/dev/null
bash "$ROOT/demo/scaffold.sh" apply "$TMP/full-renamed" >/dev/null
mv "$TMP/full-renamed/.github/ISSUE_TEMPLATE/feature_request.yml" \
   "$TMP/full-renamed/.github/ISSUE_TEMPLATE/new_component.yml"
assert_full_score "full fixture, renamed feature template (#31)" "$TMP/full-renamed"

# --json and --min-score (#104)
_json_out="$(bash "$ROOT/scripts/audit.sh" "$TMP/full" --json)"
if python3 -c '
import json, sys
d = json.load(sys.stdin)
assert d["score"] == d["total"], d
assert len(d["checks"]) == d["total"], len(d["checks"])
' <<<"$_json_out" 2>/dev/null; then
  echo "  PASS  audit.sh --json outputs valid JSON with every check"
else
  echo "  FAIL  audit.sh --json output invalid or missing checks"
  FAILURES=$((FAILURES + 1))
fi

_rc=0
bash "$ROOT/scripts/audit.sh" "$TMP/empty" --min-score 10 >/dev/null 2>&1 || _rc=$?
if [ "$_rc" -eq 1 ]; then
  echo "  PASS  audit.sh --min-score above score exits 1"
else
  echo "  FAIL  audit.sh --min-score above score exited $_rc (expected 1)"
  FAILURES=$((FAILURES + 1))
fi

_rc=0
bash "$ROOT/scripts/audit.sh" "$TMP/empty" --min-score abc >/dev/null 2>&1 || _rc=$?
if [ "$_rc" -eq 2 ]; then
  echo "  PASS  audit.sh --min-score bad value exits 2"
else
  echo "  FAIL  audit.sh --min-score bad value exited $_rc (expected 2)"
  FAILURES=$((FAILURES + 1))
fi

# Privacy / GDPR signal checks (#84)
mkdir -p "$TMP/privacy-no-notice/node_modules/pkg" "$TMP/privacy-no-notice/dist"
printf '{"dependencies":{"@vercel/analytics":"1.0.0"}}\n' > "$TMP/privacy-no-notice/package.json"
printf 'gtag("config","G-123");\n' > "$TMP/privacy-no-notice/node_modules/pkg/index.js"
printf 'gtag("config","G-123");\n' > "$TMP/privacy-no-notice/dist/bundle.js"
printf '{"packages":{"@vercel/analytics":{}}}\n' > "$TMP/privacy-no-notice/package-lock.json"
assert_audit_line "privacy check names signal and file" "$TMP/privacy-no-notice" "@vercel/analytics in package.json"
assert_audit_line "privacy check warns when notice missing" "$TMP/privacy-no-notice" "no PRIVACY.md or privacy page was detected"
assert_audit_line "privacy check states heuristic not legal advice" "$TMP/privacy-no-notice" "heuristic only, not legal advice"

cp -r "$TMP/privacy-no-notice" "$TMP/privacy-with-notice"
printf '# Privacy\nContact: privacy@example.com\n' > "$TMP/privacy-with-notice/PRIVACY.md"
assert_audit_line "privacy check finds PRIVACY.md" "$TMP/privacy-with-notice" "Privacy notice found (PRIVACY.md)"

_priv_out="$(bash "$ROOT/scripts/audit.sh" "$TMP/privacy-no-notice")"
if grep -Fq "gtag(" <<<"$_priv_out"; then
  echo "  FAIL  privacy check reported gtag( from node_modules/ or dist/"
  FAILURES=$((FAILURES + 1))
else
  echo "  PASS  privacy check ignores node_modules/ and dist/"
fi

_clean_out="$(bash "$ROOT/scripts/audit.sh" "$TMP/empty")"
if grep -Fq "Privacy & GDPR" <<<"$_clean_out"; then
  echo "  FAIL  clean fixture printed Privacy & GDPR header"
  FAILURES=$((FAILURES + 1))
else
  echo "  PASS  clean fixture prints no Privacy & GDPR header"
fi

# --- release.sh prunes empty CHANGELOG categories (#36) --------------------------------
echo ""
echo "── release.sh CHANGELOG pruning ──"

# release.sh is interactive end to end (three confirm prompts, a git commit, a tag push),
# so the pruning pass is exercised directly rather than by driving the whole script.
PRUNE_AWK="$(sed -n "/^  awk -v version=/,/^  ' CHANGELOG.md > CHANGELOG.md.pruned/p" "$ROOT/scripts/release.sh" \
  | sed -e "1s/^  awk -v version=\"\$NEW_VERSION\" '//" -e "\$d")"

prune_changelog() {  # prune_changelog <version> <file>
  awk -v version="$1" "$PRUNE_AWK" "$2"
}

CHANGELOG_FIXTURE="$TMP/CHANGELOG.md"
cat > "$CHANGELOG_FIXTURE" <<'EOF'
# Changelog

## [Unreleased]

### Added

### Changed

### Fixed

---

## [2.0.0] - 2026-09-03

### Added

### Changed
- A real change.

### Deprecated

### Removed

### Fixed

### Security

---

## [1.0.0] - 2026-01-01

### Added
- First release.
EOF

PRUNED="$(prune_changelog "2.0.0" "$CHANGELOG_FIXTURE")"

assert_pruned() {  # assert_pruned <label> <test> <pattern>
  local label="$1" mode="$2" pattern="$3"
  if [ "$mode" = "absent" ]; then
    if grep -Fq -- "$pattern" <<<"$PRUNED"; then
      echo "  FAIL  $label"
      FAILURES=$((FAILURES + 1))
    else
      echo "  PASS  $label"
    fi
  else
    if grep -Fq -- "$pattern" <<<"$PRUNED"; then
      echo "  PASS  $label"
    else
      echo "  FAIL  $label"
      FAILURES=$((FAILURES + 1))
    fi
  fi
}

# The released section keeps only the category that had content.
RELEASED_SECTION="$(awk '/^## \[2\.0\.0\]/{f=1;next} /^## \[/{f=0} f' <<<"$PRUNED")"
if [ "$(grep -c '^### ' <<<"$RELEASED_SECTION")" = "1" ]; then
  echo "  PASS  released section keeps only its non-empty category"
else
  echo "  FAIL  released section has $(grep -c '^### ' <<<"$RELEASED_SECTION") category headings, expected 1"
  FAILURES=$((FAILURES + 1))
fi
assert_pruned "released section keeps the real entry" present "- A real change."

# [Unreleased] must keep its empty categories: they are the menu for the next entry.
UNRELEASED_SECTION="$(awk '/^## \[Unreleased\]/{f=1;next} /^## \[/{f=0} f' <<<"$PRUNED")"
if [ "$(grep -c '^### ' <<<"$UNRELEASED_SECTION")" = "3" ]; then
  echo "  PASS  [Unreleased] keeps its empty categories"
else
  echo "  FAIL  [Unreleased] has $(grep -c '^### ' <<<"$UNRELEASED_SECTION") category headings, expected 3"
  FAILURES=$((FAILURES + 1))
fi

# Older sections and the section separators are untouched.
assert_pruned "older releases are untouched" present "- First release."
if [ "$(grep -c '^---$' <<<"$PRUNED")" = "$(grep -c '^---$' "$CHANGELOG_FIXTURE")" ]; then
  echo "  PASS  section separators are preserved"
else
  echo "  FAIL  section separator count changed"
  FAILURES=$((FAILURES + 1))
fi

# --- release.sh updates citation metadata (#74) ---------------------------------------
echo ""
echo "── release.sh CITATION.cff metadata ──"

CITATION_FIXTURE="$TMP/release-citation"
mkdir -p "$CITATION_FIXTURE/bin"
cat > "$CITATION_FIXTURE/pyproject.toml" <<'EOF'
[project]
version = "1.2.3"
EOF
cat > "$CITATION_FIXTURE/CITATION.cff" <<'EOF'
cff-version: 1.2.0
title: "Fixture project"
version: "1.2.3"
date-released: "2026-01-01"
EOF
cat > "$CITATION_FIXTURE/bin/git" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "diff --quiet"|"diff --cached --quiet"|"add -A"|"commit -m "*|"tag -a "*|"push origin "*) exit 0 ;;
  "remote get-url origin") echo "https://github.com/example/project.git" ;;
  *) echo "Unexpected git command: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$CITATION_FIXTURE/bin/git"
(
  cd "$CITATION_FIXTURE"
  printf 'y\nn\n' | PATH="$CITATION_FIXTURE/bin:$PATH" bash "$ROOT/scripts/release.sh" patch >/dev/null
)
CITATION_DATE=$(date +%Y-%m-%d)
if grep -qx 'version: "1.2.4"' "$CITATION_FIXTURE/CITATION.cff" \
    && grep -qx "date-released: \"$CITATION_DATE\"" "$CITATION_FIXTURE/CITATION.cff" \
    && grep -qx 'title: "Fixture project"' "$CITATION_FIXTURE/CITATION.cff"; then
  echo "  PASS  release updates CITATION.cff version and date without changing other fields"
else
  echo "  FAIL  release did not update CITATION.cff metadata as expected"
  FAILURES=$((FAILURES + 1))
fi

# --- release.sh end to end, non-interactive (#81) --------------------------------------
echo ""
echo "── release.sh --yes --no-push end to end ──"

E2E="$TMP/release-e2e"
mkdir -p "$E2E"
(
  cd "$E2E"
  git init -q
  git config user.email "test@example.com"
  git config user.name "Test"
  git config commit.gpgsign false
  git config tag.gpgsign false
  cat > pyproject.toml <<'EOF2'
[project]
version = "1.2.3"
EOF2
  cat > CHANGELOG.md <<'EOF2'
# Changelog

## [Unreleased]

### Fixed
- A fixture fix.

---

## [1.2.3] - 2026-01-01

### Added
- First release.
EOF2
  git add -A && git commit -q -m "initial"
)
E2E_DATE=$(date +%Y-%m-%d)
E2E_OUT="$( cd "$E2E" && bash "$ROOT/scripts/release.sh" minor --yes --no-push </dev/null 2>&1 )" || {
  echo "  FAIL  release.sh --yes --no-push exited non-zero"
  echo "$E2E_OUT" | tail -5
  FAILURES=$((FAILURES + 1))
}
e2e_check() {  # e2e_check <label> <command...>
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "  PASS  $label"; else echo "  FAIL  $label"; FAILURES=$((FAILURES + 1)); fi
}
e2e_check "version file bumped to 1.3.0" grep -qx 'version = "1.3.0"' "$E2E/pyproject.toml"
e2e_check "CHANGELOG has the dated 1.3.0 section" grep -qx "## \[1.3.0\] - $E2E_DATE" "$E2E/CHANGELOG.md"
e2e_check "CHANGELOG carries the released entry" grep -qx -- '- A fixture fix.' "$E2E/CHANGELOG.md"
e2e_check "release commit created" test "$(git -C "$E2E" log -1 --format=%s)" = "chore: release v1.3.0"
e2e_check "local tag v1.3.0 exists" git -C "$E2E" rev-parse -q --verify refs/tags/v1.3.0
e2e_check "working tree clean after release" test -z "$(git -C "$E2E" status --porcelain)"

# A Python repo identified only by requirements.txt must remain tag-only: there is no
# pyproject.toml version field for release.sh to read or update.
PY_REQ_ONLY="$TMP/release-requirements-only"
mkdir -p "$PY_REQ_ONLY"
printf 'requests==2.32.0\n' > "$PY_REQ_ONLY/requirements.txt"
cat > "$PY_REQ_ONLY/CHANGELOG.md" <<'EOF2'
# Changelog

## [1.0.0] - 2026-01-01

### Added
- Initial release.
EOF2
(
  cd "$PY_REQ_ONLY"
  git init -q
  git config user.email "test@example.com"
  git config user.name "Test"
  git config commit.gpgsign false
  git config tag.gpgsign false
  git add -A && git commit -q -m "initial"
)
REQ_ONLY_OUT="$(cd "$PY_REQ_ONLY" && printf 'y\nn\n' | bash "$ROOT/scripts/release.sh" patch 2>&1)"
if grep -Fq "tag-only mode" <<<"$REQ_ONLY_OUT"; then
  echo "  PASS  requirements-only Python repo uses tag-only release mode"
else
  echo "  FAIL  requirements-only Python repo did not use tag-only mode"
  FAILURES=$((FAILURES + 1))
fi

# --- detection: scripts/lib/detect-stack.sh against tests/fixtures/ --------------------
echo ""
echo "── detect-stack.sh detection ──"

# shellcheck source=scripts/lib/detect-stack.sh
source "$ROOT/scripts/lib/detect-stack.sh"

assert_detect() {  # assert_detect <label> <function> <fixture-dir> <expected>
  local label="$1" fn="$2" dir="$3" expected="$4" actual
  actual="$("$fn" "$dir")"
  if [ "$actual" = "$expected" ]; then
    echo "  PASS  $label: $fn -> '${actual:-<empty>}'"
  else
    echo "  FAIL  $label: $fn expected '${expected:-<empty>}', got '${actual:-<empty>}'"
    FAILURES=$((FAILURES + 1))
  fi
}

assert_detect "kotlin project"      detect_stack    "$FIXTURES/kotlin-project"      "kotlin"
assert_detect "scala project"       detect_stack    "$FIXTURES/scala-project"       "scala"
assert_detect "deno project"        detect_stack    "$FIXTURES/deno-project"        "deno"
assert_detect "dart project"        detect_stack    "$FIXTURES/dart-project"        "dart"
assert_detect "flutter project"     detect_stack    "$FIXTURES/flutter-project"     "flutter"
assert_detect "elixir project"      detect_stack    "$FIXTURES/elixir-project"      "elixir"
assert_detect "cmake project"       detect_stack    "$FIXTURES/cmake-project"       "cpp"
assert_detect "node beats deno config" detect_stack "$FIXTURES/node-with-deno-config" "node"
# Regression guard for the kotlin branch: plain Gradle with no Kotlin evidence must
# still resolve to java, or every Gradle repo gets misclassified.
assert_detect "gradle-java project" detect_stack    "$FIXTURES/gradle-java-project" "java"

# Orthogonal axes: the primary stack must be unchanged by either.
assert_detect "pnpm monorepo"       detect_monorepo "$FIXTURES/pnpm-monorepo"       "pnpm"
assert_detect "pnpm monorepo stack" detect_stack    "$FIXTURES/pnpm-monorepo"       "node"
assert_detect "dockerized node"     detect_docker   "$FIXTURES/dockerized-node"     "true"
assert_detect "dockerized node stack" detect_stack  "$FIXTURES/dockerized-node"     "node"
# Negative cases: neither axis may fire on a plain single-package repo.
assert_detect "no monorepo"         detect_monorepo "$FIXTURES/dockerized-node"     ""
assert_detect "no docker"           detect_docker   "$FIXTURES/pnpm-monorepo"       ""

# npm vs yarn workspaces (#39). Both spell it "workspaces" in package.json, so the
# flavour comes from "packageManager" first. The npm fixture deliberately carries a stale
# yarn.lock: a lone lockfile sniff reported yarn for a repo that had migrated to npm.
assert_detect "npm workspaces"        detect_monorepo "$FIXTURES/npm-workspaces"   "npm"
assert_detect "npm workspaces stack"  detect_stack    "$FIXTURES/npm-workspaces"   "node"
assert_detect "yarn workspaces"       detect_monorepo "$FIXTURES/yarn-workspaces"  "yarn"

# Polyglot repo (#64): Python project with package.json for docs/lint tooling.
mkdir -p "$TMP/polyglot-py-node"
printf '[project]\nname = "demo"\n' > "$TMP/polyglot-py-node/pyproject.toml"
printf 'print("hi")\n' > "$TMP/polyglot-py-node/app.py"
printf 'x = 1\n' > "$TMP/polyglot-py-node/lib.py"
printf '{"name": "docs-tooling"}\n' > "$TMP/polyglot-py-node/package.json"
assert_detect "polyglot detects all stacks" detect_stacks "$TMP/polyglot-py-node" "node python"
assert_detect "polyglot primary by source count" detect_stack "$TMP/polyglot-py-node" "python"

# Polyglot with package-lock.json present: source-file count still beats lockfile
mkdir -p "$TMP/polyglot-py-lock"
printf 'flask\n' > "$TMP/polyglot-py-lock/requirements.txt"
for _i in 1 2 3 4 5; do printf 'print(%s)\n' "$_i" > "$TMP/polyglot-py-lock/m$_i.py"; done
printf '{"name": "docs-tooling"}\n' > "$TMP/polyglot-py-lock/package.json"
printf '{"lockfileVersion": 3}\n' > "$TMP/polyglot-py-lock/package-lock.json"
assert_detect "polyglot source count beats package-lock.json" detect_stack "$TMP/polyglot-py-lock" "python"

# --- site detection: scripts/lib/detect-site.sh ----------------------------------------
echo ""
echo "── detect-site.sh detection ──"

# shellcheck source=scripts/lib/detect-site.sh
source "$ROOT/scripts/lib/detect-site.sh"

assert_detect "hugo site"     detect_site_framework "$FIXTURES/hugo-site"     "hugo"
assert_detect "eleventy site" detect_site_framework "$FIXTURES/eleventy-site" "eleventy"
# The conservative rule this detector is built on: config.toml is a generic filename, so
# it must never trigger Hugo on its own without a corroborating Hugo-only directory.
assert_detect "bare config.toml is not a site" detect_site_framework "$FIXTURES/toml-config-only" ""
assert_detect "plain node repo is not a site"  detect_site_framework "$FIXTURES/dockerized-node"  ""

# --- per-stack lookups resolve to files that actually exist ----------------------------
echo ""
echo "── per-stack template lookups ──"

for stack in node deno python rust go php dotnet ruby java swift kotlin scala generic; do
  for fn in stack_gitignore_file stack_ci_file; do
    rel="$("$fn" "$stack")"
    if [ -f "$ROOT/templates/$rel" ]; then
      echo "  PASS  $stack $fn -> $rel"
    else
      echo "  FAIL  $stack $fn -> $rel (missing under templates/)"
      FAILURES=$((FAILURES + 1))
    fi
  done
done

echo ""
echo "── apply.sh per-stack smoke test ──"

if grep -Fq 'github-actions:' "$ROOT/templates/.github/dependabot.yml" \
  && grep -Fq 'patterns:' "$ROOT/templates/.github/dependabot.yml"; then
  echo "  PASS  Dependabot groups GitHub Actions updates"
else
  echo "  FAIL  Dependabot template is missing the GitHub Actions group"
  FAILURES=$((FAILURES + 1))
fi

# Regression guard for the class of bug a real, shipped-since-v1.0.0 crash belonged to (a
# crash on every Go repo, since fixed): demo/scaffold.sh's fixture is node-only, so no
# fixture had ever run apply.sh's fill()/command tables against any other stack. This
# drives apply.sh once per detected stack against a bare marker file; a stack-specific
# crash now shows up here instead of in a user's terminal.
SMOKE_CONFIG="$TMP/smoke.oss-launch.config"
cat > "$SMOKE_CONFIG" <<'EOF'
AUTHOR="Smoke Test"
SECURITY_EMAIL="smoke@example.com"
TAGLINE="A smoke-tested project"
OWNER="smoke"
EOF

smoke_stack() {  # smoke_stack <stack> <marker-file-relative-path-or-empty> [marker-content]
  local stack="$1" marker="$2" content="${3:-}" dir err
  dir="$TMP/smoke-$stack"
  mkdir -p "$dir"
  if [ -n "$marker" ]; then
    mkdir -p "$dir/$(dirname "$marker")"
    printf '%s' "$content" > "$dir/$marker"
  fi
  printf '# smoke\n' > "$dir/README.md"
  if err="$(bash "$ROOT/scripts/apply.sh" "$dir" --config "$SMOKE_CONFIG" 2>&1 >/dev/null)"; then
    echo "  PASS  $stack: apply.sh ran clean"
  else
    echo "  FAIL  $stack: apply.sh exited non-zero -- $(tail -1 <<<"$err")"
    FAILURES=$((FAILURES + 1))
  fi
}

smoke_stack node    package.json     '{"name":"smoke","version":"0.1.0"}'
smoke_stack deno    deno.json        '{"tasks":{"dev":"deno run main.ts"}}'
smoke_stack python  pyproject.toml   $'[project]\nname = "smoke"\nversion = "0.1.0"'
smoke_stack rust    Cargo.toml       $'[package]\nname = "smoke"\nversion = "0.1.0"'
smoke_stack go      go.mod           'module smoke'
smoke_stack php     composer.json    '{"name":"smoke/smoke"}'
smoke_stack dotnet  smoke.csproj     '<Project Sdk="Microsoft.NET.Sdk"></Project>'
smoke_stack ruby    Gemfile          'source "https://rubygems.org"'
smoke_stack java    pom.xml          '<project></project>'
smoke_stack swift   Package.swift    '// swift-tools-version:5.9'
smoke_stack kotlin  build.gradle.kts 'plugins { kotlin("jvm") version "1.9.0" }'
smoke_stack scala   build.sbt        'name := "smoke"'
smoke_stack dart    pubspec.yaml     $'name: smoke\nenvironment:\n  sdk: ^3.5.0'
smoke_stack flutter pubspec.yaml     $'name: smoke\ndependencies:\n  flutter:\n    sdk: flutter\nflutter:\n  uses-material-design: true'
smoke_stack elixir  mix.exs          $'defmodule Smoke.MixProject do\n  use Mix.Project\nend'
smoke_stack cpp     CMakeLists.txt   'cmake_minimum_required(VERSION 3.20)'
smoke_stack generic ""               ""
# Stacks with no Dependabot ecosystem fall back to github-actions; the config must list it
# once, because Dependabot rejects the same ecosystem and directory twice.
for _s in scala cpp generic; do
  _n="$(grep -c 'package-ecosystem: "github-actions"' "$TMP/smoke-$_s/.github/dependabot.yml" 2>/dev/null || true)"
  if [ "$_n" = "1" ]; then
    echo "  PASS  $_s: dependabot.yml lists github-actions once"
  else
    echo "  FAIL  $_s: dependabot.yml lists github-actions $_n times"
    FAILURES=$((FAILURES + 1))
  fi
done
if grep -q 'package-ecosystem: "npm"' "$TMP/smoke-node/.github/dependabot.yml" \
  && [ "$(grep -c 'package-ecosystem: "github-actions"' "$TMP/smoke-node/.github/dependabot.yml")" = "1" ]; then
  echo "  PASS  node: dependabot.yml keeps the npm entry"
else
  echo "  FAIL  node: dependabot.yml lost its npm entry"
  FAILURES=$((FAILURES + 1))
fi
# Manifests with no version line (monorepo roots, workspace-only Cargo.toml) must fall
# back to the tag or 0.1.0 instead of crashing apply.sh under pipefail.
smoke_stack node-noversion   package.json   '{"name":"smoke","private":true,"workspaces":["packages/*"]}'
smoke_stack python-noversion pyproject.toml $'[project]\nname = "smoke"\ndynamic = ["version"]'
smoke_stack rust-noversion   Cargo.toml     $'[workspace]\nmembers = ["crates/*"]'

# Unsupported licenses must fail before any output is written rather than silently
# generating Apache-2.0 text alongside contradictory metadata.
INVALID_LICENSE_CONFIG="$TMP/invalid-license.config"
cat > "$INVALID_LICENSE_CONFIG" <<'EOF'
AUTHOR="License Test"
SECURITY_EMAIL="license@example.com"
TAGLINE="A license validation fixture"
OWNER="license-test"
LICENSE="AGPL-3.0"
EOF
INVALID_LICENSE_DIR="$TMP/invalid-license"
mkdir -p "$INVALID_LICENSE_DIR"
printf '# license test\n' > "$INVALID_LICENSE_DIR/README.md"
if invalid_output="$(bash "$ROOT/scripts/apply.sh" "$INVALID_LICENSE_DIR" --config "$INVALID_LICENSE_CONFIG" 2>&1 >/dev/null)"; then
  echo "  FAIL  unsupported license was accepted"
  FAILURES=$((FAILURES + 1))
elif grep -Fq "Supported values: MIT, Apache-2.0, BSD-3-Clause, MPL-2.0, GPL-3.0" <<<"$invalid_output" && [ ! -e "$INVALID_LICENSE_DIR/LICENSE" ]; then
  echo "  PASS  unsupported license is rejected before writing"
else
  echo "  FAIL  unsupported license error was incomplete"
  FAILURES=$((FAILURES + 1))
fi

# Monorepo workspace config (#76): npm, pnpm, cargo get per-package dependabot + CI matrix
for _mono in npm pnpm cargo; do
  _mdir="$TMP/mono-$_mono"
  mkdir -p "$_mdir/packages/alpha" "$_mdir/packages/beta" "$_mdir/docs"
  if [ "$_mono" = "cargo" ]; then
    printf '[workspace]\nmembers = ["packages/*"]\n' > "$_mdir/Cargo.toml"
    printf '[package]\nname = "alpha"\nversion = "0.1.0"\n' > "$_mdir/packages/alpha/Cargo.toml"
    printf '[package]\nname = "beta"\nversion = "0.1.0"\n' > "$_mdir/packages/beta/Cargo.toml"
    printf '[package]\nname = "docs-sample"\nversion = "0.1.0"\n' > "$_mdir/docs/Cargo.toml"
  else
    printf '{"name":"root","private":true,"workspaces":["packages/*"]}\n' > "$_mdir/package.json"
    if [ "$_mono" = "pnpm" ]; then printf 'packages:\n  - "packages/*"\n' > "$_mdir/pnpm-workspace.yaml"; fi
    printf '{"name":"alpha"}\n' > "$_mdir/packages/alpha/package.json"
    printf '{"name":"beta"}\n' > "$_mdir/packages/beta/package.json"
    printf '{"name":"docs-sample"}\n' > "$_mdir/docs/package.json"
  fi
  if ! OWNER=o REPO=r AUTHOR=a YEAR=2026 bash "$ROOT/scripts/apply.sh" "$_mdir" --config "$SMOKE_CONFIG" >/dev/null 2>&1; then
    echo "  FAIL  $_mono monorepo: apply.sh exited non-zero"
    FAILURES=$((FAILURES + 1))
    continue
  fi
  if [ "$(grep -c 'directory: "/"' "$_mdir/.github/dependabot.yml")" -ge 2 ] \
    && grep -q 'directory: "/packages/alpha"' "$_mdir/.github/dependabot.yml" \
    && grep -q 'directory: "/packages/beta"' "$_mdir/.github/dependabot.yml" \
    && ! grep -q 'directory: "/docs"' "$_mdir/.github/dependabot.yml" \
    && grep -q 'package: \["packages/alpha", "packages/beta"\]' "$_mdir/.github/workflows/ci.yml"; then
    echo "  PASS  $_mono monorepo generates per-package dependabot and CI matrix"
  else
    echo "  FAIL  $_mono monorepo dependabot or CI matrix mismatch"
    FAILURES=$((FAILURES + 1))
  fi
done

# Build output one level down (a top-level package's dist/package.json) is not a package,
# and a repo that itself lives under an examples/ or build/ folder still finds its packages.
_wsdir="$TMP/examples/build/ws"
mkdir -p "$_wsdir/web/dist" "$_wsdir/api/node_modules/dep" "$_wsdir/lib"
printf '{"name":"root","private":true,"workspaces":["web","api","lib"]}\n' > "$_wsdir/package.json"
for _p in web api lib web/dist api/node_modules/dep; do printf '{"name":"x"}\n' > "$_wsdir/$_p/package.json"; done
_ws="$(bash -c 'source "$1/scripts/lib/detect-stack.sh"; detect_workspace_dirs "$2" npm | tr "\n" " "' _ "$ROOT" "$_wsdir")"
if [ "$_ws" = "api lib web " ]; then
  echo "  PASS  workspace dirs skip nested build output and ignore where the repo lives"
else
  echo "  FAIL  workspace dirs: expected 'api lib web ', got '$_ws'"
  FAILURES=$((FAILURES + 1))
fi

# Each supported SPDX id writes its own license text, with year and author filled in
# where the text has a copyright line (MPL-2.0 and GPL-3.0 do not).
license_case() {  # license_case <spdx-id> <expected first-lines text> <expects-author: yes|no>
  local spdx="$1" title="$2" author="$3" dir="$TMP/license-$1" cfg="$TMP/license-$1.config"
  mkdir -p "$dir"
  printf '# license test\n' > "$dir/README.md"
  printf 'AUTHOR="License Author"\nSECURITY_EMAIL="license@example.com"\nTAGLINE="t"\nOWNER="o"\nLICENSE="%s"\n' "$spdx" > "$cfg"
  if ! bash "$ROOT/scripts/apply.sh" "$dir" --config "$cfg" >/dev/null 2>&1; then
    echo "  FAIL  $spdx: apply.sh exited non-zero"; FAILURES=$((FAILURES + 1)); return
  fi
  if ! head -5 "$dir/LICENSE" | grep -Fq "$title"; then
    echo "  FAIL  $spdx: LICENSE does not start with '$title'"; FAILURES=$((FAILURES + 1))
  elif grep -q '{{' "$dir/LICENSE"; then
    echo "  FAIL  $spdx: LICENSE has an unfilled {{TOKEN}}"; FAILURES=$((FAILURES + 1))
  elif [ "$author" = yes ] && ! grep -Eq "Copyright \(c\) [0-9]{4},? License Author" "$dir/LICENSE"; then
    echo "  FAIL  $spdx: copyright line not filled, got: $(grep -m1 -i 'copyright' "$dir/LICENSE")"; FAILURES=$((FAILURES + 1))
  else
    echo "  PASS  $spdx: LICENSE written from its own template"
  fi
}
license_case MIT              "MIT License"                        yes
license_case Apache-2.0       "Apache License"                     no
license_case BSD-3-Clause     "BSD 3-Clause License"               yes
license_case MPL-2.0          "Mozilla Public License Version 2.0" no
license_case GPL-3.0          "GNU GENERAL PUBLIC LICENSE"         no
license_case GPL-3.0-or-later "GNU GENERAL PUBLIC LICENSE"         no
license_case ISC              "ISC License"                        yes

# --diff previews existing files without writing either them or newly generated files.
DIFF_DIR="$TMP/diff-mode"
mkdir -p "$DIFF_DIR"
printf '# Existing contributing guide\n' > "$DIFF_DIR/CONTRIBUTING.md"
if diff_output="$(bash "$ROOT/scripts/apply.sh" "$DIFF_DIR" --config "$SMOKE_CONFIG" --diff 2>&1)" \
  && grep -Fq -- '--- CONTRIBUTING.md (current)' <<<"$diff_output" \
  && [ "$(cat "$DIFF_DIR/CONTRIBUTING.md")" = '# Existing contributing guide' ] \
  && [ ! -e "$DIFF_DIR/LICENSE" ]; then
  echo "  PASS  --diff previews skipped files without writing"
else
  echo "  FAIL  --diff did not produce a read-only preview"
  FAILURES=$((FAILURES + 1))
fi

echo ""
echo "── README template default layout ──"
README_TPL="$ROOT/templates/README.md"
prev_line=0
for heading in "## Why " "## Features" "## Quick start" "## Tech stack" "## Folder structure" "## Roadmap" "## Contributing" "## License"; do
  cur_line="$(grep -n -F -m1 "$heading" "$README_TPL" | cut -d: -f1)"
  if [ -z "$cur_line" ]; then
    echo "  FAIL  README template is missing '$heading'"
    FAILURES=$((FAILURES + 1))
  elif [ "$cur_line" -le "$prev_line" ]; then
    echo "  FAIL  README template has '$heading' out of order"
    FAILURES=$((FAILURES + 1))
  else
    echo "  PASS  '$heading' present and in order"
    prev_line="$cur_line"
  fi
done
if grep -q "$(printf '\342\200\224')" "$README_TPL"; then
  echo "  FAIL  README template contains an em dash"
  FAILURES=$((FAILURES + 1))
else
  echo "  PASS  README template has no em dash"
fi

echo ""
if [ "$FAILURES" -eq 0 ]; then
  echo "All assertions passed."
  exit 0
else
  echo "$FAILURES assertion(s) failed."
  exit 1
fi
