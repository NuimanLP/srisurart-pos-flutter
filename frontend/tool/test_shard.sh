#!/usr/bin/env bash
# The test files of one CI runner: tool/test_shard.sh <index from 0 | browser> <number of runners>
#
# `browser` = the files marked @TestOn('browser'); a plain `flutter test` skips them without a word, so
# they need a runner of their own (`--platform chrome`). All others are split as follows.
# The heaviest file first, always to the runner with the least work so far. Weights are the seconds in
# test_shard_seconds.txt, 2 for any file not listed there. A stale weight only makes a runner slower:
# every *_test.dart is in exactly one shard whatever the file says, and the job "coverage" in
# flutter.yml compares the files that really ran with the files that exist.
set -euo pipefail
index="$1" count="$2"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
browser=$(find test -name '*_test.dart' -exec grep -lE "^@TestOn\('browser'\)" {} + | LC_ALL=C sort || true)
if [[ "$index" == browser ]]; then printf '%s\n' "$browser"; exit 0; fi
find test -name '*_test.dart' | grep -vxF "${browser:--}" | LC_ALL=C sort \
  | awk 'NR == FNR { if ($1 ~ /^[0-9]+$/) w[$2] = $1; next } { print ($0 in w ? w[$0] : 2) "\t" $0 }' \
      tool/test_shard_seconds.txt - \
  | LC_ALL=C sort -t $'\t' -k1,1nr -k2,2 \
  | awk -F '\t' -v index_="$index" -v count="$count" '
      { least = 0
        for (i = 1; i < count; i++) if (load[i] + 0 < load[least] + 0) least = i
        load[least] += $1
        if (least == index_) print $2 }'
