#!/usr/bin/env bash

# Smoke test the constants cli built by the CI workflow, as a user would run it from its package.
#
#   scripts/smoke-test-cli.sh <cli> <dir>
#
# Builds each component defined by a components/<name>/wit/<name>.constants.wit with the cli, with
# the Makefile, in place of the cli it builds from the workspace, then runs one with wasmtime. The
# Makefile installs the tools the build needs, e.g. wkg to fetch the WIT dependencies, and wasmtime.
#
# <cli>     the cli to test, e.g. ./smoke/constants
# <dir>     a directory for the files of the test, e.g. smoke

set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "usage: $0 <cli> <dir>" >&2
    exit 2
fi

cd "$(dirname "$0")/.."

dir=$(mkdir -p "$2" && cd "$2" && pwd)
# absolute, make runs it from other directories. On windows the cli is constants.exe, which bash runs
# as constants.
cli="$1"
[[ "$cli" == /* ]] || cli="${PWD}/${cli}"
if [[ ! -f "$cli" && ! -f "${cli}.exe" ]]; then
    echo "no cli at $1" >&2
    exit 1
fi
"$cli" --help > /dev/null

# the components the cli builds, e.g. math for components/math/wit/math.constants.wit
components=()
for wit in components/*/wit/*.constants.wit; do
    component=$(basename "$(dirname "$(dirname "$wit")")")
    [[ "$(basename "$wit")" == "${component}.constants.wit" ]] && components+=("$component")
done
if [[ ${#components[@]} -eq 0 ]]; then
    echo "no components to build, see components/*/wit/*.constants.wit" >&2
    exit 1
fi

# the stamp make installs a tool with, e.g. `$(call tool,wasmtime-cli)` in build/tools.mk
tools_dir=$(make -s print-TOOLS_DIR)
tool() {
    local version
    version=$(make -s print-TOOLS_PINNED | tr ' ' '\n' | sed -n "s/^$1@//p")
    echo "${tools_dir}/.installed/$1@${version:-local}"
}

# the components are built into <dir>, rather than target/components, so each is built with the cli
# even when the workspace's build of it is up to date. The cli the workspace would build, a local
# tool, is a prerequisite of each component, make is told it's up to date so it isn't built.
out="${dir}/components"
rm -rf "$out"
make CONSTANTS="$cli" COMPONENTS_DIR="$out" -o "${tools_dir}/.installed/componentized-constants-cli@local" \
    "${components[@]/#/components/}"

# a component starts with the wasm magic, then the component encoding's version and layer
for component in "${components[@]}"; do
    for wasm in "${out}/${component}/${component}.wasm" "${out}/${component}/${component}.debug.wasm"; do
        if [[ "$(od -An -tx1 -N8 "$wasm" | tr -d ' \n')" != "0061736d0d000100" ]]; then
            echo "${wasm} is not a component" >&2
            exit 1
        fi
    done
done

# the component's value, wasmtime can't invoke a function returning a stream, nor tell the functions
# of the types component's interfaces apart, e.g. `max` of `%u8` and `%u16`
make "$(tool wasmtime-cli)"
wasmtime=$(make -s print-WASMTIME)
expect_value() {
    local component=$1 call=$2 want=$3 got
    got=$("$wasmtime" run --invoke "$call" "${out}/${component}/${component}.wasm" | tr -d '\r')
    if [[ "$got" != "$want" ]]; then
        echo "${component} ${call} returned ${got}, expected ${want}" >&2
        exit 1
    fi
    echo "${component} ${call} = ${got}"
}
expect_value math 'pi()' 3.141592653589793

echo "built ${#components[@]} components with ${1}: ${components[*]}"
