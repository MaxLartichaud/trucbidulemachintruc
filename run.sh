#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -n "${CARGO_TARGET_DIR:-}" && "$CARGO_TARGET_DIR" != /* ]]; then
    export CARGO_TARGET_DIR="$ROOT/$CARGO_TARGET_DIR"
fi
PUMPKIN_REF=07c5eb107981e8d8128d55bffa96ed9d1b480b6d
PATCHBUKKIT_REF=f8d11540163bab6f7155865202393262e60eb4f6

usage() {
    cat <<'EOF'
Usage: ./run.sh [setup|build|test|run] [--release] [-- <Pumpkin arguments>]

  setup   Fetch the pinned upstream sources and apply the local integration patches.
  build   Build PatchBukkit's Java JAR/native library and Pumpkin.
  test    Run Java, PatchBukkit Rust, Pumpkin command/generation tests, and WIT validation.
  test-java  Run only the Java (Gradle) tests.
  test-rust  Run only the PatchBukkit Rust library tests.
  test-core  Run only the Pumpkin command/core/world tests and WIT validation.
  run     Build, install PatchBukkit into ./run/plugins, and start Pumpkin (default).

Java 25 and stable Rust (including cargo) are required. The first build downloads
Gradle, Paper dependencies and Cargo dependencies. The server's files live in ./run.
EOF
}

apply_patch() {
    local dir="$1" patch="$2"
    if git -C "$dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
        return
    fi
    # Cargo may update PatchBukkit's lockfile when resolving the local Pumpkin paths.
    # The integration is still applied if every other file reverses cleanly.
    if git -C "$dir" apply --reverse --check --exclude=rust/Cargo.lock "$patch" >/dev/null 2>&1; then
        return
    fi
    git -C "$dir" apply --check "$patch"
    git -C "$dir" apply "$patch"
}

fetch_source() {
    local dir="$1" url="$2" ref="$3" patch="$4"
    if [[ -d "$dir" ]]; then
        if [[ ! -d "$dir/.git" ]]; then
            echo "$dir exists but is not a Git checkout" >&2
            return 1
        fi
    else
        git init -q "$dir"
        git -C "$dir" remote add origin "$url"
        git -C "$dir" fetch --depth 1 origin "$ref"
        git -C "$dir" checkout -q --detach FETCH_HEAD
    fi
    apply_patch "$dir" "$patch"
}

setup() {
    fetch_source "$ROOT/pumpkin" https://github.com/Pumpkin-MC/Pumpkin.git "$PUMPKIN_REF" "$ROOT/patches/pumpkin.patch"
    fetch_source "$ROOT/patchbukkit" https://github.com/Pumpkin-MC/PatchBukkit.git "$PATCHBUKKIT_REF" "$ROOT/patches/patchbukkit.patch"
}

profile=debug
cargo_args=()
server_args=()
command=run
if [[ $# -gt 0 && "$1" != -* ]]; then
    command="$1"
    shift
fi
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) profile=release; cargo_args+=(--release); shift ;;
        --debug) profile=debug; shift ;;
        --) shift; server_args=("$@"); break ;;
        -h|--help) usage; exit 0 ;;
        *)
            if [[ "$command" == run ]]; then server_args+=("$1"); shift
            else echo "Unknown option: $1" >&2; usage >&2; exit 2; fi ;;
    esac
done

build() {
    setup
    # Gradle produces patchbukkit.jar, which the PatchBukkit Rust build script
    # copies into resources/jassets, so the patchbukkit/rust cargo build must
    # wait for Gradle to finish. Pumpkin's build does not depend on either and
    # overlaps both. Set PATCHBUKKIT_SERIAL_BUILD=1 for the sequential order.
    if [[ -n "${PATCHBUKKIT_SERIAL_BUILD:-}" ]]; then
        (cd "$ROOT/patchbukkit/java" && ./gradlew --no-daemon :patchbukkit:jar)
        (cd "$ROOT/patchbukkit/rust" && RUST_MIN_STACK=33554432 cargo build --locked "${cargo_args[@]}")
        (cd "$ROOT/pumpkin" && cargo build --locked -p pumpkin "${cargo_args[@]}")
        return
    fi
    (cd "$ROOT/pumpkin" && cargo build --locked -p pumpkin "${cargo_args[@]}") &
    local pumpkin_pid=$!
    (cd "$ROOT/patchbukkit/java" && ./gradlew --no-daemon :patchbukkit:jar) &
    local gradle_pid=$!
    local failed=0
    wait "$gradle_pid" || failed=1
    if [[ "$failed" -ne 0 ]]; then
        wait "$pumpkin_pid" || true
        echo "error: Gradle build failed (see output above)" >&2
        return 1
    fi
    (cd "$ROOT/patchbukkit/rust" && RUST_MIN_STACK=33554432 cargo build --locked "${cargo_args[@]}") &
    local rust_pid=$!
    wait "$rust_pid" || failed=1
    wait "$pumpkin_pid" || failed=1
    if [[ "$failed" -ne 0 ]]; then
        echo "error: at least one build component failed (see output above)" >&2
        return 1
    fi
}

target_dir() {
    if [[ -n "${CARGO_TARGET_DIR:-}" ]]; then
        if [[ "$CARGO_TARGET_DIR" = /* ]]; then printf '%s\n' "$CARGO_TARGET_DIR"
        else printf '%s/%s\n' "$ROOT" "$CARGO_TARGET_DIR"; fi
    else
        printf '%s/target\n' "$1"
    fi
}

library_name() {
    case "$(uname -s)" in
        Linux*) echo libpatchbukkit.so ;;
        Darwin*) echo libpatchbukkit.dylib ;;
        MINGW*|MSYS*|CYGWIN*) echo patchbukkit.dll ;;
        *) echo "Unsupported operating system: $(uname -s)" >&2; return 1 ;;
    esac
}

run() {
    build
    local plugin target binary
    plugin="$(library_name)"
    target="$(target_dir "$ROOT/patchbukkit/rust")/$profile/$plugin"
    binary="$(target_dir "$ROOT/pumpkin")/$profile/pumpkin"
    if [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* || "$(uname -s)" == CYGWIN* ]]; then binary+=.exe; fi
    if [[ ! -f "$target" || ! -f "$binary" ]]; then
        echo "Build output missing: $target or $binary" >&2
        return 1
    fi
    mkdir -p "$ROOT/run/plugins" "$ROOT/run/patchbukkit/patchbukkit-plugins"
    cp "$target" "$ROOT/run/plugins/$plugin.tmp"
    mv -f "$ROOT/run/plugins/$plugin.tmp" "$ROOT/run/plugins/$plugin"
    cd "$ROOT/run"
    exec "$binary" "${server_args[@]}"
}

test_java() {
    setup
    (cd "$ROOT/patchbukkit/java" && ./gradlew --no-daemon :patchbukkit:jar :patchbukkit:test)
}

test_rust() {
    setup
    # The PatchBukkit Rust build script embeds ../java/patchbukkit/build/libs/patchbukkit.jar;
    # build it first when running this suite on its own (e.g. in CI without the build job).
    if [[ ! -f "$ROOT/patchbukkit/java/patchbukkit/build/libs/patchbukkit.jar" ]]; then
        (cd "$ROOT/patchbukkit/java" && ./gradlew --no-daemon :patchbukkit:jar)
    fi
    (cd "$ROOT/patchbukkit/rust" && RUST_MIN_STACK=33554432 cargo test --locked --lib "${cargo_args[@]}")
}

test_core() {
    setup
    (cd "$ROOT/pumpkin" && cargo test --locked -p pumpkin-command "${cargo_args[@]}")
    (cd "$ROOT/pumpkin" && cargo test --locked --lib -p pumpkin-core -p pumpkin-wasm-host "${cargo_args[@]}" -- suggestion_ranges admission_resyncs_permission_level_with_operator_config)
    (cd "$ROOT/pumpkin" && cargo test --locked -p pumpkin-world generation::proto_chunk_test::generated_block_entities_follow_block_state_changes "${cargo_args[@]}")
    (cd "$ROOT/pumpkin" && cargo run --locked -p pumpkin-codegen "${cargo_args[@]}" -- api check)
}

test_sources() {
    test_java
    test_rust
    test_core
}

case "$command" in
    setup) setup ;;
    build) build ;;
    test) test_sources ;;
    test-java) test_java ;;
    test-rust) test_rust ;;
    test-core) test_core ;;
    run) run ;;
    help|-h|--help) usage ;;
    *) echo "Unknown command: $command" >&2; usage >&2; exit 2 ;;
esac
