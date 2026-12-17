#!/usr/bin/env bash
# detect-privacy.sh: heuristic detection of personal-data / tracking signals for audit.sh.
# Sourced, not executed directly. Must remain compatible with bash 3.2.

# Prints lines of the form "<category>|<signal>|<relpath>" for each matched signal.
detect_privacy_signals() {
  local dir="$1"
  [ -d "$dir" ] || return 0

  local pat_file
  pat_file="$(mktemp "${TMPDIR:-/tmp}/oss-launch-privacy.XXXXXX")"
  cat > "$pat_file" <<'EOF'
@vercel/analytics
posthog-js
mixpanel
@segment/
@amplitude/
react-ga
gtag(
googletagmanager.com
connect.facebook.net
hotjar
@supabase/
firebase
next-auth
@auth/
@clerk/
@sentry/
fonts.googleapis.com
EOF

  grep -rHoF -f "$pat_file" \
    --include='package.json' --include='*.js' --include='*.jsx' \
    --include='*.ts' --include='*.tsx' --include='*.mjs' --include='*.cjs' \
    --include='*.html' --include='*.htm' --include='*.py' --include='*.rb' \
    --include='*.go' --include='*.php' --include='*.md' \
    --include='*.yml' --include='*.yaml' \
    --exclude-dir='.git' --exclude-dir='node_modules' --exclude-dir='dist' \
    --exclude-dir='build' --exclude-dir='.next' --exclude-dir='.nuxt' \
    --exclude-dir='out' --exclude-dir='target' --exclude-dir='vendor' \
    --exclude-dir='.venv' --exclude-dir='venv' \
    --exclude='package-lock.json' --exclude='yarn.lock' --exclude='pnpm-lock.yaml' \
    --exclude='bun.lockb' --exclude='Cargo.lock' --exclude='poetry.lock' \
    --exclude='Pipfile.lock' --exclude='uv.lock' --exclude='composer.lock' \
    --exclude='Gemfile.lock' --exclude='go.sum' --exclude='*.lock' \
    "$dir" 2>/dev/null \
  | awk -v prefix="${dir%/}/" '
    BEGIN {
      cat["@vercel/analytics"] = "analytics"
      cat["posthog-js"] = "analytics"
      cat["mixpanel"] = "analytics"
      cat["@segment/"] = "analytics"
      cat["@amplitude/"] = "analytics"
      cat["react-ga"] = "analytics"
      cat["gtag("] = "analytics"
      cat["googletagmanager.com"] = "analytics"
      cat["connect.facebook.net"] = "analytics"
      cat["hotjar"] = "analytics"
      cat["@supabase/"] = "accounts"
      cat["firebase"] = "accounts"
      cat["next-auth"] = "accounts"
      cat["@auth/"] = "accounts"
      cat["@clerk/"] = "accounts"
      cat["@sentry/"] = "errors"
      cat["fonts.googleapis.com"] = "assets"
    }
    {
      idx = index($0, ":")
      if (idx == 0) next
      file = substr($0, 1, idx - 1)
      sig = substr($0, idx + 1)
      sub(/\r$/, "", sig)
      if (index(file, prefix) == 1) {
        rel = substr(file, length(prefix) + 1)
      } else {
        rel = file
      }
      c = cat[sig]
      if (c != "" && !seen[c "|" sig "|" rel]++) {
        print c "|" sig "|" rel
      }
    }
  '
  rm -f "$pat_file"
}

# Prints path to privacy notice if found, else nothing.
find_privacy_notice() {
  local dir="$1"
  if [ -f "$dir/PRIVACY.md" ]; then
    echo "PRIVACY.md"
    return
  fi
  if [ -f "$dir/privacy.md" ]; then
    echo "privacy.md"
    return
  fi

  # Page/route-based privacy notices only apply to site frameworks.
  local site_fw=""
  if declare -F detect_site_framework >/dev/null 2>&1; then
    site_fw="$(detect_site_framework "$dir")"
  fi
  [ -n "$site_fw" ] || return 0

  local sub found
  for sub in pages app src/pages src/app routes src/routes content docs; do
    [ -d "$dir/$sub" ] || continue
    found="$(find "$dir/$sub" -maxdepth 3 -type f \
      \( -name 'privacy.html' -o -name 'privacy.mdx' -o -name 'privacy.tsx' -o -name 'privacy.jsx' -o -name 'privacy.astro' -o -path '*/privacy/index.*' \) \
      2>/dev/null | head -1)"
    if [ -n "$found" ]; then
      echo "${found#"$dir"/}"
      return
    fi
  done
}

# Returns 0 if the privacy notice mentions a mailto: link or email address.
privacy_notice_has_contact() {
  local file="$1"
  grep -qiE 'mailto:|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "$file" 2>/dev/null
}
