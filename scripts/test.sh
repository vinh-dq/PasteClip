#!/bin/sh
# Run the unit tests.
# With only the Command Line Tools installed, `swift test` doesn't pass the Swift Testing
# macro plugin to the compiler, so point it there explicitly.
# One at a time: many pasteboards made at once, with one that is asked for a promised picture, left the
# pasteboard server and the tests waiting for each other now and then. It takes no longer.
set -e
cd "$(dirname "$0")/.."
PLUGINS="$(dirname "$(xcrun -f swift)")/../lib/swift/host/plugins/testing"
if [ -d "$PLUGINS" ]; then
    exec swift test --no-parallel -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
fi
exec swift test --no-parallel "$@"
