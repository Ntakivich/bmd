#!/bin/sh
# Runs BMDCore tests. Works with either full Xcode or Command Line Tools only
# (CLT needs the Swift Testing macro plugin path passed explicitly).
cd "$(dirname "$0")/../Packages/BMDCore" || exit 1
PLUGINS=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
if [ "$(xcode-select -p)" = "/Library/Developer/CommandLineTools" ] && [ -d "$PLUGINS" ]; then
  exec swift test -Xswiftc -plugin-path -Xswiftc "$PLUGINS" "$@"
fi
exec swift test "$@"
