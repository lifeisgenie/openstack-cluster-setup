#!/bin/bash
# 전체 테스트. Docker가 필요하다. 독립된 부분마다 컨테이너를 따로 띄워 동시에 돌린다.
set -euo pipefail
cd "$(dirname "$0")/.."
docker build -q -t ocs-fake Tests/fake >/dev/null &
b=$!
# 빌드가 실패하면 이전 실행 파일로 테스트하지 않도록 여기서 멈춘다.
out=$(swift build --product selftest 2>&1) || { echo "$out"; exit 1; }
wait $b
names=(); trap 'docker rm -f "${names[@]}" >/dev/null 2>&1; rm -rf "$log"' EXIT
log=$(mktemp -d); pids=(); port=2231
for part in build portal transfer; do
  n="ocs-test-$part"; names+=("$n")
  docker run -d --rm --name "$n" -p "127.0.0.1:$port:22" ocs-fake >/dev/null
  ( sleep 1; OCS_TEST_PORT=$port OCS_TEST_PART=$part .build/debug/selftest >"$log/$part" 2>&1 ) & pids+=($!)
  port=$((port + 1))
done
OCS_TEST_PART=install .build/debug/selftest >"$log/install" 2>&1 & pids+=($!)
rc=0; for p in "${pids[@]}"; do wait "$p" || rc=1; done
for part in build portal transfer install; do echo "== $part"; cat "$log/$part"; done
exit $rc
