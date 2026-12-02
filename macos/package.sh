#!/bin/bash
# Kept for habit: the DMG is made by ./build.sh --release now.
exec "$(dirname "$0")/build.sh" --release "$@"
