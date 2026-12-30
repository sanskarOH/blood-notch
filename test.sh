#!/bin/sh
# Runs every check: types, the Blood tests, and the native rules under the sanitizers.
set -eu
cd "$(dirname "$0")"
blood check
blood test
mkdir -p build
clang -g -fsanitize=address,undefined -fobjc-arc -Inative native/tests/native_tests.m -o build/native_tests \
    -framework AppKit -framework EventKit -framework IOKit -framework ServiceManagement
build/native_tests
