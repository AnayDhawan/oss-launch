#!/usr/bin/env bash
# detect-privacy.sh: heuristic detection of personal-data / tracking signals for audit.sh.
# Sourced, not executed directly. Must remain compatible with bash 3.2.

# Prints lines of the form "<category>|<signal>|<relpath>" for each matched signal.
detect_privacy_signals() {
  local dir="$1"
  local file rel

  # Exclude node_modules, lockfiles, build outputs, VCS, and vendor dirs.
  while IFS= read -r file; do
    [ -f "$file" ] || continue
    rel="${file#"$dir"/}"
    case "$rel" in
      package-lock.json|yarn.lock|pnpm-lock.yaml|bun.lockb|Cargo.lock|poetry.lock|Pipfile.lock|uv.lock|composer.lock|Gemfile.lock|go.sum|*.lock)
        continue
        ;;
    esac

    _scan_privacy_file "$file" "$rel"
  done < <(
    find "$dir" -maxdepth 5 \
      \( -name .git -o -name node_modules -o -name dist -o -name build -o -name .next -o -name .nuxt -o -name out -o -name target -o -name vendor -o -name .venv -o -name venv \) -prune \
      -o -type f \( -name 'package.json' -o -name '*.js' -o -name '*.jsx' -o -name '*.ts' -o -name '*.tsx' -o -name '*.mjs' -o -name '*.cjs' -o -name '*.html' -o -name '*.htm' -o -name '*.py' -o -name '*.rb' -o -name '*.go' -o -name '*.php' -o -name '*.md' -o -name '*.yml' -o -name '*.yaml' \) -print 2>/dev/null
  )
}

_scan_privacy_file() {
  local file="$1" rel="$2" sig
  for sig in "@vercel/analytics" "posthog-js" "mixpanel" "@segment/" "@amplitude/" "react-ga" "gtag(" "googletagmanager.com" "connect.facebook.net" "hotjar"; do
    if grep -qF "$sig" "$file" 2>/dev/null; then
      printf 'analytics|%s|%s\n' "$sig" "$rel"
    fi
  done
  for sig in "@supabase/" "firebase" "next-auth" "@auth/" "@clerk/"; do
    if grep -qF "$sig" "$file" 2>/dev/null; then
      printf 'accounts|%s|%s\n' "$sig" "$rel"
    fi
  done
  for sig in "@sentry/"; do
    if grep -qF "$sig" "$file" 2>/dev/null; then
      printf 'errors|%s|%s\n' "$sig" "$rel"
    fi
  done
  for sig in "fonts.googleapis.com"; do
    if grep -qF "$sig" "$file" 2>/dev/null; then
      printf 'assets|%s|%s\n' "$sig" "$rel"
    fi
  done
}

# Prints path to privacy notice if found, else nothing.
find_privacy_notice() {
  local dir="$1"
  if [ -f "$dir/PRIVACY.md" ]; then
    echo "PRIVACY.md"
    return
  fi
  local found
  found="$(find "$dir" -maxdepth 4 \
    \( -name .git -o -name node_modules -o -name dist -o -name build -o -name .next -o -name out \) -prune \
    -o -type f \( -iname '*privacy*' \) -print 2>/dev/null | head -1)"
  if [ -n "$found" ]; then
    echo "${found#"$dir"/}"
  fi
}

# Returns 0 if the privacy notice mentions a contact email or mailto/contact.
privacy_notice_has_contact() {
  local file="$1"
  grep -qiE 'mailto:|@|contact' "$file" 2>/dev/null
}
