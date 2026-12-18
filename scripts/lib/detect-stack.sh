#!/usr/bin/env bash
# detect-stack.sh: stack detection + per-stack command/template lookup.
# Mirrors the marker-file table in references/scan.md. Sourced, not executed directly.

# detect_stacks <dir> -> prints all detected stack names (space-separated), or "generic"
detect_stacks() {
  local dir="$1" stacks=()
  [ -f "$dir/package.json" ] && stacks+=("node")
  if [ -f "$dir/deno.json" ] || [ -f "$dir/deno.jsonc" ]; then stacks+=("deno"); fi
  if [ -f "$dir/pyproject.toml" ] || [ -f "$dir/setup.py" ] || [ -f "$dir/requirements.txt" ] || [ -f "$dir/setup.cfg" ]; then stacks+=("python"); fi
  [ -f "$dir/Cargo.toml" ] && stacks+=("rust")
  [ -f "$dir/go.mod" ] && stacks+=("go")
  [ -f "$dir/composer.json" ] && stacks+=("php")
  if ls "$dir"/*.csproj "$dir"/*.sln >/dev/null 2>&1; then stacks+=("dotnet"); fi
  [ -f "$dir/Gemfile" ] && stacks+=("ruby")
  [ -f "$dir/build.sbt" ] && stacks+=("scala")
  if _is_kotlin_project "$dir"; then stacks+=("kotlin"); fi
  if [ -f "$dir/pom.xml" ] || [ -f "$dir/build.gradle" ] || [ -f "$dir/build.gradle.kts" ]; then
    # Only add java if kotlin or scala wasn't already matched for the same project
    case " ${stacks[*]:-} " in
      *" kotlin "*|*" scala "*) ;;
      *) stacks+=("java") ;;
    esac
  fi
  [ -f "$dir/Package.swift" ] && stacks+=("swift")
  if [ -f "$dir/pubspec.yaml" ]; then
    # A Flutter app or package declares the Flutter SDK in pubspec.yaml; plain Dart does not.
    if grep -qE '^[[:space:]]*sdk:[[:space:]]*flutter|^flutter:' "$dir/pubspec.yaml" 2>/dev/null; then
      stacks+=("flutter")
    else
      stacks+=("dart")
    fi
  fi
  [ -f "$dir/mix.exs" ] && stacks+=("elixir")
  [ -f "$dir/CMakeLists.txt" ] && stacks+=("cpp")

  if [ "${#stacks[@]}" -eq 0 ]; then
    echo "generic"
  else
    echo "${stacks[*]}"
  fi
}

_stack_has_lockfile() {
  local dir="$1" stack="$2"
  case "$stack" in
    node)   [ -f "$dir/package-lock.json" ] || [ -f "$dir/yarn.lock" ] || [ -f "$dir/pnpm-lock.yaml" ] ;;
    deno)   [ -f "$dir/deno.lock" ] ;;
    python) [ -f "$dir/poetry.lock" ] || [ -f "$dir/Pipfile.lock" ] || [ -f "$dir/uv.lock" ] || [ -f "$dir/pdm.lock" ] ;;
    rust)   [ -f "$dir/Cargo.lock" ] ;;
    go)     [ -f "$dir/go.sum" ] ;;
    php)    [ -f "$dir/composer.lock" ] ;;
    ruby)   [ -f "$dir/Gemfile.lock" ] ;;
    swift)  [ -f "$dir/Package.resolved" ] ;;
    dart|flutter) [ -f "$dir/pubspec.lock" ] ;;
    elixir) [ -f "$dir/mix.lock" ] ;;
    java|kotlin) [ -f "$dir/gradle.lockfile" ] ;;
    *)      return 1 ;;
  esac
}

_stack_source_count() {
  local dir="$1" stack="$2"
  local args=()
  case "$stack" in
    node)   args=(-name '*.js' -o -name '*.ts' -o -name '*.jsx' -o -name '*.tsx' -o -name '*.mjs' -o -name '*.cjs') ;;
    deno)   args=(-name '*.ts' -o -name '*.tsx' -o -name '*.js' -o -name '*.mjs') ;;
    python) args=(-name '*.py') ;;
    rust)   args=(-name '*.rs') ;;
    go)     args=(-name '*.go') ;;
    php)    args=(-name '*.php') ;;
    dotnet) args=(-name '*.cs' -o -name '*.fs' -o -name '*.vb') ;;
    ruby)   args=(-name '*.rb') ;;
    scala)  args=(-name '*.scala') ;;
    kotlin) args=(-name '*.kt' -o -name '*.kts') ;;
    java)   args=(-name '*.java') ;;
    swift)  args=(-name '*.swift') ;;
    dart|flutter) args=(-name '*.dart') ;;
    elixir) args=(-name '*.ex' -o -name '*.exs') ;;
    cpp)    args=(-name '*.c' -o -name '*.cc' -o -name '*.cpp' -o -name '*.cxx' -o -name '*.h' -o -name '*.hpp') ;;
    *)      echo 0; return ;;
  esac
  find "$dir" -maxdepth 4 \
    \( -name .git -o -name node_modules -o -name vendor -o -name target -o -name dist -o -name build -o -name .venv -o -name venv \) -prune \
    -o -type f \( "${args[@]}" \) -print 2>/dev/null | wc -l | tr -d ' '
}

# detect_stack <dir> -> prints primary stack name on stdout.
# When multiple stacks are present, ranks by source-file count first, using
# lockfile presence to break ties, then detection order.
detect_stack() {
  local dir="$1" all stacks
  all="$(detect_stacks "$dir")"
  read -r -a stacks <<< "$all"
  if [ "${#stacks[@]}" -eq 1 ]; then
    echo "${stacks[0]}"
    return
  fi

  local best="${stacks[0]}" best_lock=-1 best_count=-1 s lock count
  for s in "${stacks[@]}"; do
    if _stack_has_lockfile "$dir" "$s"; then lock=1; else lock=0; fi
    count="$(_stack_source_count "$dir" "$s")"
    if [ "$count" -gt "$best_count" ] || { [ "$count" -eq "$best_count" ] && [ "$lock" -gt "$best_lock" ]; }; then
      best="$s"
      best_lock="$lock"
      best_count="$count"
    fi
  done
  echo "$best"
}

_is_kotlin_project() {  # internal: positive evidence of Kotlin, not just of Gradle
  local dir="$1" f
  for f in "$dir/build.gradle.kts" "$dir/build.gradle"; do
    # `kotlin("jvm")`, `kotlin("multiplatform")`, `id "org.jetbrains.kotlin.jvm"`, ...
    [ -f "$f" ] && grep -qE 'kotlin\(|org\.jetbrains\.kotlin' "$f" 2>/dev/null && return 0
  done
  # No plugin declaration but real Kotlin sources present (depth-limited: a stray .kt
  # in a deep vendor dir should not reclassify a Java repo).
  find "$dir" -maxdepth 5 -name '*.kt' -not -path '*/build/*' -not -path '*/.git/*' \
    -print -quit 2>/dev/null | grep -q . && return 0
  return 1
}

# --- Orthogonal detection ---------------------------------------------------------------
# A repo has exactly one primary language stack, but it can simultaneously be a monorepo
# and/or containerised. These are separate axes, not more `detect_stack` branches: a
# pnpm workspace is still "node", it just needs extra setup guidance.

detect_monorepo() {  # detect_monorepo <dir> -> prints the workspace flavour, or nothing
  local dir="$1"
  if [ -f "$dir/pnpm-workspace.yaml" ] || [ -f "$dir/pnpm-workspace.yml" ]; then
    echo "pnpm"
  elif [ -f "$dir/package.json" ] && grep -q '"workspaces"' "$dir/package.json" 2>/dev/null; then
    # npm and yarn both spell it "workspaces" in package.json, so the flavour has to come
    # from elsewhere. Corepack's "packageManager" field is the only declaration the repo
    # makes on purpose, so it wins outright. Failing that, prefer the lockfile that is
    # actually current: a migration commonly leaves the old lockfile behind, and a lone
    # yarn.lock sniff then reports yarn for a repo that has moved to npm.
    _js_workspace_flavour "$dir"
  elif [ -f "$dir/Cargo.toml" ] && grep -qE '^\[workspace\]' "$dir/Cargo.toml" 2>/dev/null; then
    echo "cargo"
  elif [ "$(find "$dir" -maxdepth 3 -name go.mod -not -path '*/.git/*' 2>/dev/null | wc -l)" -gt 1 ]; then
    # More than one go.mod means multiple modules, whether or not go.work exists.
    echo "go"
  fi
}

_js_workspace_flavour() {  # internal: npm vs yarn for a package.json "workspaces" repo
  local dir="$1" declared=""
  # "packageManager": "yarn@4.1.0" / "npm@10.5.0" -- an explicit statement, not a guess.
  if [ -f "$dir/package.json" ]; then
    declared="$(sed -nE 's/.*"packageManager"[[:space:]]*:[[:space:]]*"([a-z]+)@?.*/\1/p' \
      "$dir/package.json" 2>/dev/null | head -1)"
  fi
  case "$declared" in
    yarn) echo "yarn"; return ;;
    npm)  echo "npm";  return ;;
  esac

  # No declaration: fall back to lockfiles. When both exist (a half-finished migration),
  # the newer one is the live one.
  if [ -f "$dir/yarn.lock" ] && [ -f "$dir/package-lock.json" ]; then
    if [ "$dir/package-lock.json" -nt "$dir/yarn.lock" ]; then echo "npm"; else echo "yarn"; fi
  elif [ -f "$dir/yarn.lock" ]; then echo "yarn"
  else echo "npm"
  fi
}

# detect_workspace_dirs <dir> <monorepo> -> prints relative package directories (one per line)
detect_workspace_dirs() {
  local dir="$1" mono="$2" marker="" f rel
  case "$mono" in
    npm|pnpm|yarn) marker="package.json" ;;
    cargo)         marker="Cargo.toml" ;;
    *)             return ;;
  esac
  while IFS= read -r f; do
    rel="${f#"$dir"/}"
    rel="${rel%/"$marker"}"
    [ -n "$rel" ] && [ "$rel" != "$marker" ] && printf '%s\n' "$rel"
  done < <(
    find "$dir" -mindepth 2 -maxdepth 3 -name "$marker" \
      -not -path "$dir/.git/*" -not -path "$dir/node_modules/*" -not -path "$dir/target/*" \
      -not -path "$dir/dist/*" -not -path "$dir/build/*" \
      -not -path "$dir/*/node_modules/*" -not -path "$dir/*/target/*" \
      -not -path "$dir/*/dist/*" -not -path "$dir/*/build/*" \
      -not -path "$dir/docs/*" -not -path "$dir/examples/*" -not -path "$dir/fixtures/*" 2>/dev/null | sort
  )
}

detect_docker() {  # detect_docker <dir> -> prints "true" when containerised, else nothing
  local dir="$1"
  if [ -f "$dir/Dockerfile" ] || [ -f "$dir/docker-compose.yml" ] \
     || [ -f "$dir/docker-compose.yaml" ] || [ -f "$dir/compose.yaml" ] \
     || [ -f "$dir/compose.yml" ]; then
    echo "true"
  fi
}

# Java is the one stack whose commands depend on a build tool the marker file does not
# name: pom.xml means Maven, build.gradle{,.kts} means Gradle, and a repo can carry both.
# The command tables below take an optional <dir> so they can resolve that the same way
# java-ci.yml does at runtime, instead of emitting a `mvn ... || ./gradlew ...` shell
# fallback chain into CONTRIBUTING.md prose, where a reader would have to run the first
# command, watch it fail, and infer that the second one was the real instruction.
_java_build_tool() {  # _java_build_tool <dir> -> maven | gradle | (empty when unknown)
  local dir="${1:-}"
  [ -n "$dir" ] || return 0
  if [ -f "$dir/pom.xml" ]; then echo "maven"
  elif [ -f "$dir/build.gradle" ] || [ -f "$dir/build.gradle.kts" ]; then echo "gradle"
  fi
}

# Per-stack: ecosystem id (for dependabot), install/dev/verify commands (for CONTRIBUTING.md).
stack_ecosystem() {
  case "$1" in
    node) echo "npm" ;; python) echo "pip" ;; rust) echo "cargo" ;; go) echo "gomod" ;;
    php) echo "composer" ;; dotnet) echo "nuget" ;; ruby) echo "bundler" ;;
    java) echo "maven" ;; swift) echo "swift" ;;
    dart|flutter) echo "pub" ;; elixir) echo "mix" ;;
    # Dependabot has no CMake ecosystem, so cpp keeps the github-actions fallback below.
    # scala is detected via build.sbt, and Dependabot has no sbt ecosystem, so it falls
    # back to github-actions rather than claiming a maven/gradle setup it does not have.
    kotlin) echo "gradle" ;;
    deno) echo "deno" ;; scala) echo "github-actions" ;;
    *) echo "github-actions" ;;
  esac
}

stack_install_cmd() {  # stack_install_cmd <stack> [dir]
  case "$1" in
    node) echo "npm install" ;; deno) echo "deno install" ;; python) echo "pip install -e .[dev]" ;;
    rust) echo "cargo build" ;; go) echo "go build ./..." ;;
    php) echo "composer install" ;; dotnet) echo "dotnet restore" ;;
    ruby) echo "bundle install" ;;
    java)
      case "$(_java_build_tool "${2:-}")" in
        maven)  echo "mvn install -DskipTests" ;;
        gradle) echo "./gradlew build -x test" ;;
        *)      echo "mvn install -DskipTests   # or: ./gradlew build -x test, if this project builds with Gradle" ;;
      esac
      ;;
    swift) echo "swift build" ;;
    dart) echo "dart pub get" ;; flutter) echo "flutter pub get" ;;
    elixir) echo "mix deps.get" ;; cpp) echo "cmake -S . -B build && cmake --build build" ;;
    kotlin) echo "./gradlew build -x test" ;; scala) echo "sbt compile" ;;
    *) echo "(no install step needed)" ;;
  esac
}

stack_dev_cmd() {  # stack_dev_cmd <stack> [dir]
  case "$1" in
    node) echo "npm run dev --if-present" ;; deno) echo "deno task dev" ;;
    python) echo "(entry point varies -- see pyproject.toml's [project.scripts] or README)" ;;
    rust) echo "cargo run" ;; go) echo "go run ." ;;
    php) echo "php -S localhost:8000" ;; dotnet) echo "dotnet run" ;;
    ruby) echo "bundle exec rackup" ;;
    java)
      case "$(_java_build_tool "${2:-}")" in
        maven)  echo "mvn spring-boot:run   # or the exec goal this project uses" ;;
        gradle) echo "./gradlew run" ;;
        *)      echo "mvn spring-boot:run   # or: ./gradlew run, if this project builds with Gradle" ;;
      esac
      ;;
    swift) echo "swift run" ;;
    dart) echo "dart run" ;; flutter) echo "flutter run" ;;
    elixir) echo "iex -S mix" ;; cpp) echo "(run the binary cmake built under build/)" ;;
    kotlin) echo "./gradlew run" ;; scala) echo "sbt run" ;;
    *) echo "(no dev server for this project type)" ;;
  esac
}

stack_verify_cmd() {  # stack_verify_cmd <stack> [dir]
  case "$1" in
    node) echo "npm test" ;; deno) echo "deno test" ;; python) echo "pytest" ;; rust) echo "cargo test" ;;
    go) echo "go test ./..." ;; php) echo "composer test" ;; dotnet) echo "dotnet test" ;;
    ruby) echo "bundle exec rspec" ;;
    java)
      case "$(_java_build_tool "${2:-}")" in
        maven)  echo "mvn verify" ;;
        gradle) echo "./gradlew test" ;;
        *)      echo "mvn verify   # or: ./gradlew test, if this project builds with Gradle" ;;
      esac
      ;;
    swift) echo "swift test" ;;
    dart) echo "dart test" ;; flutter) echo "flutter test" ;;
    elixir) echo "mix test" ;; cpp) echo "ctest --test-dir build --output-on-failure" ;;
    kotlin) echo "./gradlew test" ;; scala) echo "sbt test" ;;
    *) echo "(add your test command here)" ;;
  esac
}

stack_test_cmd() {  # short form for the PR-template checklist ({{TEST_COMMAND}}); [dir] optional
  case "$1" in
    node) echo "npm test" ;; deno) echo "deno test" ;; python) echo "pytest" ;; rust) echo "cargo test" ;;
    go) echo "go test ./..." ;; php) echo "composer test" ;; dotnet) echo "dotnet test" ;;
    ruby) echo "bundle exec rspec" ;;
    java) if [ "$(_java_build_tool "${2:-}")" = "gradle" ]; then echo "./gradlew test"; else echo "mvn verify"; fi ;;
    swift) echo "swift test" ;;
    dart) echo "dart test" ;; flutter) echo "flutter test" ;;
    elixir) echo "mix test" ;; cpp) echo "ctest --test-dir build --output-on-failure" ;;
    kotlin) echo "./gradlew test" ;; scala) echo "sbt test" ;;
    *) echo "your test command" ;;
  esac
}

stack_gitignore_file() {  # relative to templates/
  case "$1" in
    node) echo "gitignore/node.gitignore" ;; deno) echo "gitignore/deno.gitignore" ;; python) echo "gitignore/python.gitignore" ;;
    rust) echo "gitignore/rust.gitignore" ;; go) echo "gitignore/go.gitignore" ;;
    php) echo "gitignore/php.gitignore" ;; dotnet) echo "gitignore/dotnet.gitignore" ;;
    ruby) echo "gitignore/ruby.gitignore" ;; java) echo "gitignore/java.gitignore" ;;
    swift) echo "gitignore/swift.gitignore" ;; dart|flutter) echo "gitignore/dart.gitignore" ;;
    elixir) echo "gitignore/elixir.gitignore" ;; cpp) echo "gitignore/cpp.gitignore" ;;
    kotlin) echo "gitignore/kotlin.gitignore" ;; scala) echo "gitignore/scala.gitignore" ;;
    *) echo "gitignore/generic.gitignore" ;;
  esac
}

stack_ci_file() {  # relative to templates/
  case "$1" in
    node) echo ".github/workflows/node-ci.yml" ;; deno) echo ".github/workflows/deno-ci.yml" ;; python) echo ".github/workflows/python-ci.yml" ;;
    rust) echo ".github/workflows/rust-ci.yml" ;; go) echo ".github/workflows/go-ci.yml" ;;
    php) echo ".github/workflows/php-ci.yml" ;; dotnet) echo ".github/workflows/dotnet-ci.yml" ;;
    ruby) echo ".github/workflows/ruby-ci.yml" ;; java) echo ".github/workflows/java-ci.yml" ;;
    swift) echo ".github/workflows/swift-ci.yml" ;;
    dart) echo ".github/workflows/dart-ci.yml" ;; flutter) echo ".github/workflows/flutter-ci.yml" ;;
    elixir) echo ".github/workflows/elixir-ci.yml" ;; cpp) echo ".github/workflows/cpp-ci.yml" ;;
    kotlin) echo ".github/workflows/kotlin-ci.yml" ;; scala) echo ".github/workflows/scala-ci.yml" ;;
    *) echo ".github/workflows/generic-ci.yml" ;;
  esac
}
