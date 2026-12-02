#!/bin/zsh
# 编译并运行 runner_test.swift：App 的 Runner ↔ dockyard.py ↔ 假 spd_dump
set -eu
S=${0:A:h:h}
T=$(mktemp -d "${TMPDIR:-/tmp}/dockyardrunner.XXXXXX")
trap 'rm -rf "$T"' EXIT
/usr/bin/python3 -I $S/test/mkdev.py $T/dev >/dev/null
/usr/bin/python3 -I $S/test/mkzip.py $T/dev $T/ufi.zip >/dev/null
/usr/bin/python3 -I -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' $T/ufi.zip $T/unz
printf '#!/bin/sh\nexec /usr/bin/python3 -I %s/test/fake_spd_dump.py "$@"\n' "$S" > $T/spd; chmod +x $T/spd
swiftc -swift-version 5 -parse-as-library -o $T/rt $S/app/Runner.swift $S/app/Library.swift $S/test/runner_test.swift 2>&1 | grep -v warning || true
DOCKYARD_TOOL=$S/dockyard.py DOCKYARD_SPD=$T/spd DOCKYARD_BACKUPS=$T/backups DOCKYARD_MIN_FREE_GIB=0 DOCKYARD_CONFIG=$T/config.json DOCKYARD_LOGS=$T/logs FAKE_ZIP=$T/ufi.zip FAKE_FOLDER=$T/unz/backup_1234 FAKE_DEV=$T/dev $T/rt
