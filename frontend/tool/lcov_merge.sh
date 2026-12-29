#!/usr/bin/env bash
# Merge the lcov files of the test shards: tool/lcov_merge.sh a/lcov.info b/lcov.info > merged.info
#
# A source file that two shards load has a record in each. A line counts as covered when any shard hit
# it, exactly as in one single `flutter test --coverage` run; adding up LF/LH would count it twice.
set -euo pipefail
awk '
  { sub(/\r$/, "") }
  /^SF:/ { file = substr($0, 4); if (!(file in seen)) { seen[file] = 1; files[++n] = file } next }
  /^DA:/ {
    split(substr($0, 4), da, ",")
    key = file SUBSEP da[1]
    if (!(key in hits)) lines[file] = lines[file] " " da[1]
    hits[key] += da[2]
  }
  END {
    for (i = 1; i <= n; i++) {
      file = files[i]; found = split(lines[file], line, " "); hit = 0
      print "SF:" file
      for (j = 1; j <= found; j++) {
        print "DA:" line[j] "," hits[file, line[j]]
        if (hits[file, line[j]] > 0) hit++
      }
      print "LF:" found; print "LH:" hit; print "end_of_record"
    }
  }' "$@"
