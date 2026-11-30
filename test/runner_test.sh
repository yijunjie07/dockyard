#!/bin/zsh
# 编译并运行 runner_test.swift：App 的 Runner ↔ dockyard.py ↔ 假 spd_dump
set -eu
S=${0:A:h:h}
T=$(mktemp -d "${TMPDIR:-/tmp}/dockyardrunner.XXXXXX")
trap 'rm -rf "$T"' EXIT
/usr/bin/python3 -I $S/test/mkdev.py $T/dev >/dev/null
printf '#!/bin/sh\nexec /usr/bin/python3 -I %s/test/fake_spd_dump.py "$@"\n' "$S" > $T/spd; chmod +x $T/spd
swiftc -swift-version 5 -parse-as-library -o $T/rt $S/app/Runner.swift $S/test/runner_test.swift 2>&1 | grep -v warning || true
DOCKYARD_TOOL=$S/dockyard.py DOCKYARD_SPD=$T/spd DOCKYARD_BACKUPS=$T/backups DOCKYARD_MIN_FREE_GIB=0 FAKE_DEV=$T/dev $T/rt
