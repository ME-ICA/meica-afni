#!/usr/bin/env bash
set -u

IMAGE="${IMAGE:-quay.io/pypa/manylinux2014_x86_64}"
OUTDIR="${OUTDIR:-$PWD/dist}"
CID="meica-afni-diag-$$"

echo "==== HOST INFO ===="
echo "PWD: $PWD"
echo "OUTDIR raw: $OUTDIR"
OUTDIR="$(readlink -f "$OUTDIR" 2>/dev/null || realpath -m "$OUTDIR")"
echo "OUTDIR abs: $OUTDIR"
mkdir -p "$OUTDIR"
echo
id
echo
ls -ld "$OUTDIR"
stat -c 'OUTDIR stat: path=%n mode=%A uid=%u gid=%g owner=%U group=%G fs=%T' "$OUTDIR" 2>/dev/null || true
df -h "$OUTDIR" || true
findmnt -T "$OUTDIR" || true

echo
echo "==== HOST WRITE TEST ===="
HOST_TEST="$OUTDIR/host_write_test_$$.txt"
if echo "host wrote this at $(date)" > "$HOST_TEST"; then
  echo "HOST WRITE OK: $HOST_TEST"
  ls -l "$HOST_TEST"
else
  echo "HOST WRITE FAILED"
fi

echo
echo "==== DOCKER BASIC INFO ===="
docker version || exit 1
docker info 2>/dev/null | egrep 'Root Dir|Storage Driver|Security Options|Cgroup|Docker Root Dir|Operating System|Kernel Version' || true

echo
echo "==== TEST 1: docker run, no mount, create file in /tmp, docker cp out ===="
docker rm -f "$CID-nomount" >/dev/null 2>&1 || true

if docker run \
  --name "$CID-nomount" \
  --security-opt apparmor=unconfined \
  "$IMAGE" \
  bash -lc '
set -e
echo "inside no-mount container"
id
pwd
echo "container wrote this at $(date)" > /tmp/diag_nomount.txt
tar -C /tmp -czf /tmp/diag_nomount.tar.gz diag_nomount.txt
ls -lh /tmp/diag_nomount.txt /tmp/diag_nomount.tar.gz
'; then
  echo "docker run no-mount completed"
else
  echo "docker run no-mount FAILED"
fi

if docker cp "$CID-nomount:/tmp/diag_nomount.tar.gz" "$OUTDIR/diag_nomount.tar.gz"; then
  echo "docker cp no-mount OK"
  ls -lh "$OUTDIR/diag_nomount.tar.gz"
  tar -tzf "$OUTDIR/diag_nomount.tar.gz" || true
else
  echo "docker cp no-mount FAILED"
fi

docker rm -f "$CID-nomount" >/dev/null 2>&1 || true

echo
echo "==== TEST 2: docker run with bind mount /out, write inside /out ===="
docker rm -f "$CID-mount" >/dev/null 2>&1 || true

if docker run \
  --name "$CID-mount" \
  --security-opt apparmor=unconfined \
  -v "$OUTDIR:/out" \
  "$IMAGE" \
  bash -lc '
set -e
echo "inside mounted container"
id
echo
echo "mounts containing /out:"
cat /proc/mounts | grep " /out " || true
echo
ls -ld /out
stat -c "INSIDE /out stat: path=%n mode=%A uid=%u gid=%g owner=%U group=%G fs=%T" /out 2>/dev/null || true
df -h /out || true

echo "attempting direct write to /out"
echo "container wrote this at $(date)" > /out/diag_bind_write.txt
mkdir -p /out/diag_bind_dir
echo "nested write" > /out/diag_bind_dir/nested.txt
tar -C /out -czf /out/diag_bind.tar.gz diag_bind_write.txt diag_bind_dir/nested.txt
ls -lah /out | head -50
'; then
  echo "docker run bind-mount completed"
else
  echo "docker run bind-mount FAILED"
fi

echo
echo "HOST view after bind-mount test:"
ls -lah "$OUTDIR" | head -80
[ -f "$OUTDIR/diag_bind_write.txt" ] && cat "$OUTDIR/diag_bind_write.txt" || echo "diag_bind_write.txt not visible on host"
[ -f "$OUTDIR/diag_bind.tar.gz" ] && tar -tzf "$OUTDIR/diag_bind.tar.gz" || echo "diag_bind.tar.gz not visible on host"

docker rm -f "$CID-mount" >/dev/null 2>&1 || true

echo
echo "==== TEST 3: named container + docker cp after completion ===="
docker rm -f "$CID-cp" >/dev/null 2>&1 || true

if docker run \
  --name "$CID-cp" \
  --security-opt apparmor=unconfined \
  "$IMAGE" \
  bash -lc '
set -e
mkdir -p /tmp/diag_runtime/bin /tmp/diag_runtime/audit
echo "fake binary" > /tmp/diag_runtime/bin/3dinfo
chmod +x /tmp/diag_runtime/bin/3dinfo
echo "audit" > /tmp/diag_runtime/audit/test.txt
tar -C /tmp -czf /tmp/diag_runtime.tar.gz diag_runtime
ls -lh /tmp/diag_runtime.tar.gz
'; then
  echo "docker run cp-test completed"
else
  echo "docker run cp-test FAILED"
fi

echo "Inspecting stopped container before docker cp:"
docker ps -a --filter "name=$CID-cp"

if docker cp "$CID-cp:/tmp/diag_runtime.tar.gz" "$OUTDIR/diag_runtime.tar.gz"; then
  echo "docker cp stopped-container OK"
  ls -lh "$OUTDIR/diag_runtime.tar.gz"
  rm -rf "$OUTDIR/diag_runtime"
  tar -C "$OUTDIR" -xzf "$OUTDIR/diag_runtime.tar.gz"
  find "$OUTDIR/diag_runtime" -maxdepth 3 -type f -ls
else
  echo "docker cp stopped-container FAILED"
fi

docker rm -f "$CID-cp" >/dev/null 2>&1 || true

echo
echo "==== FINAL HOST TREE ===="
find "$OUTDIR" -maxdepth 3 -printf '%M %u:%g %p\n' | sort | head -200

echo
echo "==== SUMMARY ===="
echo "If TEST 1 works but TEST 2 fails: bind mount permissions/mapping are broken in LXC; use docker cp strategy."
echo "If TEST 1 fails: docker cp from stopped containers is broken or blocked."
echo "If TEST 2 writes but files are not visible on host: OUTDIR path resolution/bind target mismatch."
echo "If all tests pass: the build script is likely writing tarball under another OUTDIR or cleanup is removing it."
