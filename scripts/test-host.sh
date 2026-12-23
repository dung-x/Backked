#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build/test

CC_BIN="${CC:-cc}"
echo "Using compiler: $($CC_BIN --version | head -n 1)"

# The shared C core is plain C11/POSIX and has no zlib dependency. Build it
# with ASan and UBSan so parser, ZIP and archive validation regressions fail CI.
"$CC_BIN" \
    -std=gnu11 -O1 -g -Wall -Wextra -Werror \
    -fsanitize=address,undefined -fno-omit-frame-pointer \
    -Ishared/include \
    shared/src/*.c tests/test_core.c \
    -o build/test/test_core_asan

ASAN_OPTIONS=detect_leaks=1:strict_string_checks=1 \
UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 \
    ./build/test/test_core_asan
