#!/usr/bin/env bash

# ==============================================================================
# ME-ICA 4 AFNI Runtime Builder
# ==============================================================================
#
# Build script for the ME-ICA 4 distributed AFNI runtime.
#
# This script builds a self-contained Linux x86_64 runtime environment for
# ME-ICA 4, including the AFNI command-line tools required by the ME-ICA
# preprocessing and decomposition workflow, selected AFNI standard-space
# templates, autoboxed template targets for functional image alignment, and
# selected user-facing utilities such as dcm2niix. The resulting runtime is
# intended to be invoked internally by meica.py and by generated *meica**.sh
# execution scripts, so that ME-ICA processing uses a known, distributed AFNI
# toolchain without modifying or depending on the user's system AFNI
# installation.
#
# The build strategy emphasizes portability and reproducibility:
#
# - builds against a manylinux2014-compatible Linux base;
# - statically links sensitive compiler/runtime dependencies where practical,
# including OpenMP/libgomp;
# - bundles non-core runtime libraries required by AFNI/SUMA tools;
# - leaves the host system responsible for the core Linux/glibc ABI;
# - uses RPATH-based library resolution rather than global LD_LIBRARY_PATH;
# - packages AFNI template assets and autoboxed variants into the runtime;
# - separates user-facing utilities from the internal AFNI runtime binaries.
#
# Copyright (c) 2026 EyeThree, Inc.
# Developer: Prantik Kundu, PhD
#
# Please cite:
#
# MEICA4: Quantitative Precision Functional Mapping:
# Stable high-dimensional fMRI decomposition and artifact-resolved denoising
# of multi-echo fMRI
#
# Prantik Kundu & R. Nathan Spreng
# Whitepaper: 10.17605/OSF.IO/DN9BM
# ==============================================================================


set -euo pipefail

IMAGE="${IMAGE:-quay.io/pypa/manylinux2014_x86_64}"
AFNI_BRANCH="${AFNI_BRANCH:-master}"
DCM2NIIX_REF="${DCM2NIIX_REF:-v1.0.20250505}"
ROOT="${ROOT:-$PWD/meica-afni-build}"
CID="${CID:-meica-afni-build-$$}"

mkdir -p "$ROOT"

cat > "$ROOT/run_inside.sh" <<'INNER'
#!/usr/bin/env bash
set -euo pipefail

export AFNI_BRANCH="${AFNI_BRANCH:-master}"
export DCM2NIIX_REF="${DCM2NIIX_REF:-v1.0.20250505}"
export WORK=/work
export PREFIX=/work/static-deps
export AFNI_SRC=/work/src/afni
export AFNI_OUT=/work/runtime/meica-afni-runtime
export MARKERS=/work/.done
export SCRIPTS=/work/scripts
export LOGS=/work/logs

mkdir -p "$PREFIX" "$AFNI_OUT/bin" "$AFNI_OUT/utils" "$AFNI_OUT/lib" "$AFNI_OUT/audit" \
         "$MARKERS" "$SCRIPTS" "$LOGS" /work/src /work/runtime

run_stage() {
  local name="$1"
  local script="$SCRIPTS/$name.sh"
  local marker="$MARKERS/$name.done"

  if [ -f "$marker" ]; then
    echo "==== SKIP $name ===="
    return 0
  fi

  echo "==== RUN $name ===="
  bash "$script" 2>&1 | tee "$LOGS/$name.log"
  touch "$marker"
}

cat > "$SCRIPTS/00_packages.sh" <<'EOF'
set -euo pipefail

yum install -y \
  git wget curl tar gzip bzip2 xz \
  gcc gcc-c++ gcc-gfortran make cmake patch yasm \
  tcsh perl python3 \
  zlib-devel libjpeg-turbo-devel expat-devel motif-devel \
  glib2-devel netpbm-devel \
  libX11-devel libXt-devel libXext-devel libXmu-devel libXpm-devel \
  libXft-devel libXi-devel libSM-devel libICE-devel \
  libXrender-devel libXcursor-devel libXinerama-devel libXrandr-devel \
  libXfixes-devel libXdamage-devel libXxf86vm-devel \
  mesa-libGL-devel mesa-libGLU-devel mesa-libGLw-devel mesa-dri-drivers \
  libdrm-devel \
  which file findutils binutils patchelf gdb

yum clean all

echo "==== package/header/compiler preflight ===="
command -v gcc
command -v gfortran
command -v make
command -v patchelf
command -v readelf

test -f /usr/include/X11/Intrinsic.h
test -f /usr/include/Xm/Xm.h
test -f /usr/include/GL/gl.h
test -f /usr/include/GL/glu.h

echo "GLw headers:"
find /usr/include -name '*GLw*' -o -name '*MDraw*' | sort || true

echo "Compiler/OpenMP preflight:"
gcc --version | head -3 || true
echo "libgomp.a:    $(gcc -print-file-name=libgomp.a || true)"
echo "libgomp.so.1: $(gcc -print-file-name=libgomp.so.1 || true)"

GOMP_A="$(gcc -print-file-name=libgomp.a || true)"
if [ -z "$GOMP_A" ] || [ "$GOMP_A" = "libgomp.a" ] || [ ! -f "$GOMP_A" ]; then
  echo "ERROR: static OpenMP runtime libgomp.a not found"
  exit 1
fi
EOF

cat > "$SCRIPTS/01_static_deps.sh" <<'EOF'
set -euo pipefail
cd /work/src

if [ ! -f "$PREFIX/lib/libgsl.a" ]; then
  wget -nc -q https://ftp.gnu.org/gnu/gsl/gsl-2.7.1.tar.gz
  rm -rf gsl-2.7.1
  tar xf gsl-2.7.1.tar.gz
  cd gsl-2.7.1
  ./configure --prefix="$PREFIX" --enable-static --disable-shared
  make -j"$(nproc)"
  make install
  cd /work/src
fi

if [ ! -f "$PREFIX/lib/libz.a" ]; then
  wget -nc -q https://zlib.net/fossils/zlib-1.2.13.tar.gz
  rm -rf zlib-1.2.13
  tar xf zlib-1.2.13.tar.gz
  cd zlib-1.2.13
  ./configure --prefix="$PREFIX" --static
  make -j"$(nproc)"
  make install
  cd /work/src
fi

if [ ! -f "$PREFIX/lib/libexpat.a" ]; then
  wget -nc -q https://github.com/libexpat/libexpat/releases/download/R_2_6_4/expat-2.6.4.tar.gz
  rm -rf expat-2.6.4
  tar xf expat-2.6.4.tar.gz
  cd expat-2.6.4
  ./configure --prefix="$PREFIX" --enable-static --disable-shared
  make -j"$(nproc)"
  make install
  cd /work/src
fi

if [ ! -f "$PREFIX/lib/libjpeg.a" ]; then
  wget -nc -q https://downloads.sourceforge.net/project/libjpeg-turbo/2.1.5.1/libjpeg-turbo-2.1.5.1.tar.gz
  rm -rf libjpeg-turbo-2.1.5.1 libjpeg-turbo-build
  tar xf libjpeg-turbo-2.1.5.1.tar.gz
  mkdir -p libjpeg-turbo-build
  cd libjpeg-turbo-build
  cmake ../libjpeg-turbo-2.1.5.1 \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DENABLE_SHARED=OFF \
    -DENABLE_STATIC=ON \
    -DWITH_JPEG8=ON
  make -j"$(nproc)"
  make install

  mkdir -p "$PREFIX/lib"
  for a in libjpeg.a libturbojpeg.a; do
    found="$(find /work/src "$PREFIX" -name "$a" | head -1 || true)"
    [ -n "$found" ] || { echo "ERROR: could not find $a"; exit 1; }
    cp -avL "$found" "$PREFIX/lib/$a"
  done
  cd /work/src
fi

if [ ! -f "$PREFIX/lib/libpng.a" ]; then
  wget -nc -q https://download.sourceforge.net/libpng/libpng-1.6.43.tar.gz
  rm -rf libpng-1.6.43
  tar xf libpng-1.6.43.tar.gz
  cd libpng-1.6.43
  CPPFLAGS="-I$PREFIX/include" LDFLAGS="-L$PREFIX/lib" \
    ./configure --prefix="$PREFIX" --enable-static --disable-shared
  make -j"$(nproc)"
  make install
  cd /work/src
fi

test -f "$PREFIX/lib/libgsl.a"
test -f "$PREFIX/lib/libgslcblas.a"
test -f "$PREFIX/include/gsl/gsl_multifit.h"
test -f "$PREFIX/lib/libz.a"
test -f "$PREFIX/lib/libexpat.a"
test -f "$PREFIX/lib/libjpeg.a"
test -f "$PREFIX/lib/libpng.a"
EOF

cat > "$SCRIPTS/02_afni_source.sh" <<'EOF'
set -euo pipefail

if [ ! -d "$AFNI_SRC/.git" ]; then
  rm -rf "$AFNI_SRC"
  git clone --depth 1 --branch "$AFNI_BRANCH" https://github.com/afni/afni.git "$AFNI_SRC"
else
  cd "$AFNI_SRC"
  git fetch --depth 1 origin "$AFNI_BRANCH"
  git checkout "$AFNI_BRANCH"
  git reset --hard "origin/$AFNI_BRANCH" || true
fi

cd "$AFNI_SRC"
git rev-parse HEAD > /work/afni_git_revision.txt
cat /work/afni_git_revision.txt
EOF

cat > "$SCRIPTS/03_afni_makefile.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

cp Makefile.linux_openmp_64 Makefile

find "$AFNI_SRC/src" -type f -name "Makefile*" \
  -exec sed -i "s/-V 34//g" {} \;

GOMP_A="$(gcc -print-file-name=libgomp.a || true)"
if [ -z "$GOMP_A" ] || [ "$GOMP_A" = "libgomp.a" ] || [ ! -f "$GOMP_A" ]; then
  echo "ERROR: static OpenMP runtime libgomp.a not found"
  exit 1
fi

echo "Using static OpenMP runtime for AFNI link lines:"
echo "  $GOMP_A"

cat >> Makefile <<EOF_MAKE

# ---- ME-ICA runtime build overrides ----
# Policy:
#   - Compile with OpenMP where AFNI wants it.
#   - Do not ship dynamic libgomp.so.1.
#   - Inject static libgomp.a into AFNI link lines so GCC's later dynamic
#     -lgomp from -fopenmp is dropped by --as-needed once symbols are resolved.
#   - Leave glibc/core ABI to host.
#   - Bundle X11/Motif/Mesa/support libs dynamically later.

STATIC_GOMP_A = $GOMP_A

EXTRA_CFLAGS += -I/work/static-deps/include -Iptaylor
EXTRA_LFLAGS += -L/work/static-deps/lib

LFLAGS += -L/work/static-deps/lib -static-libgcc -static-libgfortran

LLIBS = -L. -L/work/static-deps/lib \
        -Wl,--as-needed \
        \$(STATIC_GOMP_A) \
        -lmri -lf2c \
        -lpng -ljpeg -lz \
        -Wl,-Bstatic -lexpat -Wl,-Bdynamic \
        -lpthread -lm -ldl -lc \
        -L/work/static-deps/lib \
        -Wl,-Bstatic -lexpat -lpng -ljpeg -lz -lgsl -lgslcblas -Wl,-Bdynamic \
        -lpthread -lm -ldl

LLIBS_X11 = -lXm -lGLU -lGL -lXt -lX11 -lXmu -lXext -lXi -lXpm -lXft -lSM -lICE

SUMA_GL_LIBS = -lGLU -lGL
SUMA_X11_LIBS = -lXm -lXt -lX11 -lXmu -lXext -lXi -lXpm -lXft -lSM -lICE
XLIBS = \$(SUMA_GL_LIBS) \$(SUMA_X11_LIBS) -lpthread -lutil -lm -ldl
GL_LIBS = \$(SUMA_GL_LIBS)

PLFLAGS =

GSL_LIBS = -Wl,-Bstatic -lgsl -lgslcblas -Wl,-Bdynamic
ZLIB_LIBS = -Wl,-Bstatic -lz -Wl,-Bdynamic
JPEG_LIBS = -Wl,-Bstatic -ljpeg -Wl,-Bdynamic
PNG_LIBS = -Wl,-Bstatic -lpng -lz -Wl,-Bdynamic

EOF_MAKE

echo "==== Makefile override tail ===="
tail -100 Makefile
EOF

cat > "$SCRIPTS/04_afni_libs.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

export CPATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:${CPATH:-}"
export C_INCLUDE_PATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:${C_INCLUDE_PATH:-}"
export LIBRARY_PATH="/work/static-deps/lib:${LIBRARY_PATH:-}"

build_libsegtools_direct() {
  echo "==== direct build of libsegtools.a in avovk with static GSL paths ===="
  cd "$AFNI_SRC/src/avovk"

  ./@MakeLocalMake

  sed -i \
    -e 's#-I/usr/local/include#-I/work/static-deps/include -I/usr/local/include#g' \
    -e 's#-L/usr/local/lib#-L/work/static-deps/lib -L/usr/local/lib#g' \
    Makefile

  echo "==== avovk Makefile GSL path audit ===="
  grep -n "static-deps\|gsl\|usr/local" Makefile || true

  CPATH="/work/static-deps/include:${CPATH:-}" \
  C_INCLUDE_PATH="/work/static-deps/include:${C_INCLUDE_PATH:-}" \
  LIBRARY_PATH="/work/static-deps/lib:${LIBRARY_PATH:-}" \
    make libsegtools.a

  test -f libsegtools.a
  cp -avL libsegtools.a "$AFNI_SRC/src/libsegtools.a"

  cd "$AFNI_SRC/src"
  ls -lh "$AFNI_SRC/src/libsegtools.a"
}

build_libtracktools_best_effort() {
  echo "==== build libtracktools.a best effort ===="
  cd "$AFNI_SRC/src"

  make libtracktools.a || true

  if [ ! -f "$AFNI_SRC/src/libtracktools.a" ] && [ -d "$AFNI_SRC/src/ptaylor" ]; then
    echo "Trying ptaylor/libtracktools.a"
    (
      cd "$AFNI_SRC/src/ptaylor"
      CPATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:${CPATH:-}" \
      C_INCLUDE_PATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:${C_INCLUDE_PATH:-}" \
      LIBRARY_PATH="/work/static-deps/lib:${LIBRARY_PATH:-}" \
        make libtracktools.a
    ) || true
  fi

  found="$(find "$AFNI_SRC/src" -name libtracktools.a -type f | head -1 || true)"
  if [ -n "$found" ] && [ "$found" != "$AFNI_SRC/src/libtracktools.a" ]; then
    cp -avL "$found" "$AFNI_SRC/src/libtracktools.a"
  fi

  [ -f "$AFNI_SRC/src/libtracktools.a" ] && ls -lh "$AFNI_SRC/src/libtracktools.a" || true
}

make AFNI_version.h
make libmri.a
make libmrix.a || true
make libcoxplot.a
make libf2c.a
make lib3DEdge.a || true

if [ ! -f "$AFNI_SRC/src/libsegtools.a" ]; then
  build_libsegtools_direct || true
fi

build_libtracktools_best_effort || true

echo "==== available local AFNI archives ===="
ls -lh \
  libmri.a libmrix.a libcoxplot.a libf2c.a \
  lib3DEdge.a libsegtools.a libtracktools.a \
  2>/dev/null || true

echo "==== TrackIO files ===="
find "$AFNI_SRC/src" -name TrackIO.h -o -name TrackIO.c | sort || true
EOF

cat > "$SCRIPTS/05_afni_bins.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

cat > /work/meica_afni_bins.txt <<'EOF_BINS'
3dinfo
3dcalc
3drefit
3dTshift
3dDespike
3dvolreg
3dAllineate
3dZcat
3dUnifize
3dAutobox
3dCM
3dWarp
3dWarpDrive
3dZeropad
3dfractionize
3dresample
3dQwarp
3dNwarpApply
3dAutomask
3dmask_tool
3dTstat
3dBrickStat
3dBlurInMask
3dDetrend
3dBandpass
3dbucket
3dTcat
3dLocalstat
3daxialize
3dcopy
3ddot
3drename
3dAttribute
3dnewid
3ddup
3dEmpty
1dcat
nifti_tool
cat_matvec
ccalc
Vecwarp
EOF_BINS

: > "$AFNI_OUT/audit/build_failures.txt"

while read -r b; do
  [ -z "$b" ] && continue
  echo "==== building $b ===="
  if ! make "$b"; then
    echo "$b" | tee -a "$AFNI_OUT/audit/build_failures.txt"
  fi
done < /work/meica_afni_bins.txt

echo "==== post-core-build dynamic libgomp scan, source tree ===="
: > "$AFNI_OUT/audit/source_tree_dynamic_libgomp_after_05.txt"
while IFS= read -r f; do
  if file "$f" | grep -q ELF; then
    if readelf -d "$f" 2>/dev/null | grep -q 'libgomp'; then
      echo "$f" | tee -a "$AFNI_OUT/audit/source_tree_dynamic_libgomp_after_05.txt"
      readelf -d "$f" | grep libgomp | tee -a "$AFNI_OUT/audit/source_tree_dynamic_libgomp_after_05.txt"
    fi
  fi
done < <(find "$AFNI_SRC/src" -maxdepth 2 -type f -perm /111 2>/dev/null)
EOF

cat > "$SCRIPTS/06_suma_preflight.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

: > "$AFNI_OUT/audit/suma_preflight.txt"

{
  echo "==== locate SUMA segmentation / skullstrip sources ===="
  find SUMA . -maxdepth 3 \( \
    -name '*Skull*Strip*.c' \
    -o -name '*3dSeg*.c' \
    -o -name '*Seg*.c' \
    -o -name 'TrackIO.*' \
  \) | sort

  echo
  echo "==== core SUMA headers ===="
  find SUMA . -maxdepth 3 \( \
    -name 'SUMA_suma.h' \
    -o -name 'SUMA_SegFunc.h' \
    -o -name 'SUMA_SegOpts.h' \
    -o -name 'TrackIO.h' \
  \) | sort

  echo
  echo "==== external header checks ===="
  ls -lh /usr/include/X11/Intrinsic.h || true
  ls -lh /usr/include/Xm/Xm.h || true
  ls -lh /usr/include/GL/gl.h || true
  ls -lh /usr/include/GL/glu.h || true
  find /usr/include -name '*GLw*' -o -name '*MDraw*' | sort || true

  echo
  echo "==== required archives so far ===="
  ls -lh libsegtools.a libtracktools.a libmri.a libmrix.a libcoxplot.a libf2c.a 2>/dev/null || true

  echo
  echo "SUMA preflight only; actual SUMA builds are in 08_suma_bins."
} | tee "$AFNI_OUT/audit/suma_preflight.txt"
EOF

cat > "$SCRIPTS/07_targeted_fixes.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

CC_BIN="${CC:-$(command -v gcc || command -v cc || true)}"
if [ -z "$CC_BIN" ]; then
  echo "ERROR: could not find gcc or cc in container PATH"
  echo "PATH=$PATH"
  exit 1
fi
echo "Using compiler: $CC_BIN"

GOMP_A="$("$CC_BIN" -print-file-name=libgomp.a || true)"
if [ -z "$GOMP_A" ] || [ "$GOMP_A" = "libgomp.a" ] || [ ! -f "$GOMP_A" ]; then
  echo "ERROR: could not locate static OpenMP runtime libgomp.a"
  echo "  CC_BIN=$CC_BIN"
  echo "  GOMP_A=$GOMP_A"
  exit 1
fi

echo "Static OpenMP runtime:"
echo "  $GOMP_A"

build_3dDespike_static_gomp() {
  echo "==== targeted 3dDespike rebuild with static libgomp ===="

  cd "$AFNI_SRC/src"

  rm -f 3dDespike 3dDespike.o

  local COMMON_INC
  COMMON_INC="-I. -I/usr/local/afniX/include -I/usr/include -Icoxplot \
-Inifti/nifti2 -Inifti/niftilib -Inifti/nifticdf -Inifti/znzlib \
-I3DEdge/src -Irickr -Ileej3 -Iptaylor -If2c -I/work/static-deps/include"

  local COMMON_DEF
  COMMON_DEF="-O2 -m64 -fPIC -DREAD_WRITE_64 -DLINUX2 -Wcomment -Wformat \
-DUSE_TRACING -DHAVE_XDBE -DDONT_USE_XTDESTROY -D_GNU_SOURCE -DREPLACE_XT \
-DHAVE_ZLIB -DHAVE_GIFTI -fopenmp -DUSE_OMP"

  "$CC_BIN" $COMMON_DEF -c 3dDespike.c $COMMON_INC -o 3dDespike.o

  "$CC_BIN" -O2 -m64 -fPIC \
    -o 3dDespike 3dDespike.o \
    -static-libgcc -static-libgfortran \
    -L. -L/usr/lib64 -L/work/static-deps/lib \
    -Wl,--start-group \
      "$GOMP_A" \
      -lmri -lf2c \
      -Wl,-Bstatic -lexpat -lpng -ljpeg -lz -lgsl -lgslcblas -Wl,-Bdynamic \
    -Wl,--end-group \
    -lpthread -lutil -lm -ldl -lc

  echo "==== 3dDespike static-gomp dependency audit ===="
  file ./3dDespike
  readelf -d ./3dDespike | egrep 'NEEDED|RPATH|RUNPATH' || true

  if readelf -d ./3dDespike | grep -q 'libgomp'; then
    echo "ERROR: 3dDespike still has a dynamic libgomp dependency"
    readelf -d ./3dDespike | grep libgomp
    exit 1
  fi

  echo "==== 3dDespike smoke test ===="
  ./3dDespike -help >/tmp/3dDespike_help.txt 2>&1 || {
    echo "ERROR: rebuilt 3dDespike still fails"
    cat /tmp/3dDespike_help.txt || true
    exit 1
  }

  echo "3dDespike rebuilt successfully with static libgomp"
  ls -lh ./3dDespike
}

build_3dDespike_static_gomp

echo "==== dynamic libgomp scan after targeted 3dDespike rebuild ===="
: > "$AFNI_OUT/audit/source_tree_dynamic_libgomp_after_07.txt"
while IFS= read -r f; do
  if file "$f" | grep -q ELF; then
    if readelf -d "$f" 2>/dev/null | grep -q 'libgomp'; then
      echo "$f" | tee -a "$AFNI_OUT/audit/source_tree_dynamic_libgomp_after_07.txt"
      readelf -d "$f" | grep libgomp | tee -a "$AFNI_OUT/audit/source_tree_dynamic_libgomp_after_07.txt"
    fi
  fi
done < <(find "$AFNI_SRC/src" -maxdepth 2 -type f -perm /111 2>/dev/null)

echo "==== X11 / Xt header preflight for adwarp ===="
test -f /usr/include/X11/Intrinsic.h
ls -lh /usr/include/X11/Intrinsic.h

COMMON_INC="-I. -I/usr/local/afniX/include -I/usr/include -Icoxplot \
-Inifti/nifti2 -Inifti/niftilib -Inifti/nifticdf -Inifti/znzlib \
-I3DEdge/src -Irickr -Ileej3 -Iptaylor -If2c -I/work/static-deps/include"

COMMON_DEF="-O2 -m64 -fPIC -DREAD_WRITE_64 -DLINUX2 -Wcomment -Wformat \
-DUSE_TRACING -DHAVE_XDBE -DDONT_USE_XTDESTROY -D_GNU_SOURCE -DREPLACE_XT \
-DHAVE_ZLIB -DHAVE_GIFTI"

echo "==== targeted adwarp build ===="

if make adwarp; then
  echo "adwarp built via AFNI Makefile"
else
  echo "AFNI Makefile adwarp failed; trying manual volume-only link"

  OPTIONAL_AFNI_LIBS=""
  [ -f ./libmrix.a ]       && OPTIONAL_AFNI_LIBS="$OPTIONAL_AFNI_LIBS -lmrix"
  [ -f ./lib3DEdge.a ]     && OPTIONAL_AFNI_LIBS="$OPTIONAL_AFNI_LIBS -l3DEdge"
  [ -f ./libtracktools.a ] && OPTIONAL_AFNI_LIBS="$OPTIONAL_AFNI_LIBS -ltracktools"

  echo "AFNI libs available for manual link:"
  ls -lh libmri.a libmrix.a libcoxplot.a libf2c.a lib3DEdge.a libtracktools.a 2>/dev/null || true
  echo "OPTIONAL_AFNI_LIBS=$OPTIONAL_AFNI_LIBS"

  VOL_LIBS="-L. -L/work/static-deps/lib \
  -Wl,--start-group \
    -lmri $OPTIONAL_AFNI_LIBS -lcoxplot -lf2c \
    -Wl,-Bstatic -lexpat -lpng -ljpeg -lz -lgsl -lgslcblas -Wl,-Bdynamic \
  -Wl,--end-group \
  -lXt -lX11 -lSM -lICE \
  -lpthread -lutil -lm -ldl -lc"

  "$CC_BIN" $COMMON_DEF -c adwarp.c $COMMON_INC -o adwarp.o
  "$CC_BIN" -o adwarp adwarp.o $VOL_LIBS
fi

ls -lh adwarp 2>/dev/null || true
EOF

cat > "$SCRIPTS/08_suma_bins.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

echo "==== targeted SUMA build stage: 3dSkullStrip + 3dSeg ===="

: > "$AFNI_OUT/audit/suma_build_failures.txt"

build_libsegtools_direct() {
  echo "==== direct build of libsegtools.a in avovk with static GSL paths ===="

  cd "$AFNI_SRC/src/avovk"

  ./@MakeLocalMake

  sed -i \
    -e 's#-I/usr/local/include#-I/work/static-deps/include -I/usr/local/include#g' \
    -e 's#-L/usr/local/lib#-L/work/static-deps/lib -L/usr/local/lib#g' \
    Makefile

  echo "==== avovk Makefile GSL path audit ===="
  grep -n "static-deps\|gsl\|usr/local" Makefile || true

  CPATH="/work/static-deps/include:${CPATH:-}" \
  C_INCLUDE_PATH="/work/static-deps/include:${C_INCLUDE_PATH:-}" \
  LIBRARY_PATH="/work/static-deps/lib:${LIBRARY_PATH:-}" \
    make libsegtools.a

  test -f libsegtools.a
  cp -avL libsegtools.a "$AFNI_SRC/src/libsegtools.a"

  cd "$AFNI_SRC/src"
  ls -lh "$AFNI_SRC/src/libsegtools.a"
}

build_libtracktools_best_effort() {
  echo "==== build libtracktools.a best effort ===="
  cd "$AFNI_SRC/src"

  make libtracktools.a || true

  if [ ! -f "$AFNI_SRC/src/libtracktools.a" ] && [ -d "$AFNI_SRC/src/ptaylor" ]; then
    echo "Trying ptaylor/libtracktools.a"
    (
      cd "$AFNI_SRC/src/ptaylor"
      CPATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:${CPATH:-}" \
      C_INCLUDE_PATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:${C_INCLUDE_PATH:-}" \
      LIBRARY_PATH="/work/static-deps/lib:${LIBRARY_PATH:-}" \
        make libtracktools.a
    ) || true
  fi

  found="$(find "$AFNI_SRC/src" -name libtracktools.a -type f | head -1 || true)"
  if [ -n "$found" ] && [ "$found" != "$AFNI_SRC/src/libtracktools.a" ]; then
    cp -avL "$found" "$AFNI_SRC/src/libtracktools.a"
  fi

  [ -f "$AFNI_SRC/src/libtracktools.a" ] && ls -lh "$AFNI_SRC/src/libtracktools.a" || true
}

echo "==== external header preflight ===="
for h in \
  /usr/include/X11/Intrinsic.h \
  /usr/include/Xm/Xm.h \
  /usr/include/GL/gl.h \
  /usr/include/GL/glu.h
do
  if [ ! -f "$h" ]; then
    echo "ERROR: missing required header: $h"
    exit 1
  fi
  ls -lh "$h"
done

echo "==== GLw headers ===="
find /usr/include -name '*GLw*' -o -name '*MDraw*' | sort || true

echo "==== TrackIO preflight ===="
find "$AFNI_SRC/src" -name TrackIO.h -o -name TrackIO.c | sort

if ! find "$AFNI_SRC/src" -name TrackIO.h | grep -q . ; then
  echo "ERROR: TrackIO.h not found in AFNI source tree"
  exit 1
fi

export CPATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:$AFNI_SRC/src/SUMA:${CPATH:-}"
export C_INCLUDE_PATH="/work/static-deps/include:$AFNI_SRC/src/ptaylor:$AFNI_SRC/src/SUMA:${C_INCLUDE_PATH:-}"
export LIBRARY_PATH="/work/static-deps/lib:${LIBRARY_PATH:-}"

CC_BIN="${CC:-$(command -v gcc || command -v cc || true)}"
if [ -z "$CC_BIN" ]; then
  echo "ERROR: could not find gcc or cc"
  exit 1
fi

COMMON_CC="$CC_BIN -O2 -m64 -fPIC -DREAD_WRITE_64 -DLINUX2 -Wcomment -Wformat \
-DUSE_TRACING -DHAVE_XDBE -DDONT_USE_XTDESTROY -D_GNU_SOURCE -DREPLACE_XT"

SUMA_INCLUDE_PATH="-IGLw_local -I. -I/usr/local/afniX/include -I/usr/include \
-I.. -I../niml -Igts/src \
-I/usr/include/glib-1.2 -I/usr/include/glib-2.0 -I/usr/lib64/glib-2.0/include \
-I../nifti/nifti2 -I../nifti/niftilib -I../nifti/nifticdf -I../nifti/znzlib \
-I../3DEdge/src -I../rickr -IGLUT -I../f2c -I../coxplot -I../ptaylor \
-I/work/static-deps/include"

SUMA_LINK_PATH="-L.. -L. -L../ptaylor -L/usr/lib64 -L/work/static-deps/lib \
-static-libgcc -static-libgfortran"

SUMA_X11_LIBS="-lXm -lXt -lX11 -lXmu -lXext -lXi -lXpm -lXft -lSM -lICE"

SUMA_LINK_LIB="libGLws.a -lGLU -lGL ${SUMA_X11_LIBS} \
-L. -L.. -L../ptaylor -L/work/static-deps/lib \
-Wl,--as-needed \
-lmri -lf2c \
-Wl,-Bstatic -lexpat -lpng -ljpeg -lz -lgsl -lgslcblas -Wl,-Bdynamic \
-lpthread -lutil -lm -ldl -lc"

echo "==== SUMA link config ===="
echo "COMMON_CC=$COMMON_CC"
echo "SUMA_INCLUDE_PATH=$SUMA_INCLUDE_PATH"
echo "SUMA_LINK_PATH=$SUMA_LINK_PATH"
echo "SUMA_LINK_LIB=$SUMA_LINK_LIB"

echo "==== required AFNI static libs for SUMA segmentation targets ===="

if [ ! -f "$AFNI_SRC/src/libsegtools.a" ]; then
  build_libsegtools_direct
fi

if [ ! -f "$AFNI_SRC/src/libtracktools.a" ]; then
  build_libtracktools_best_effort
fi

for lib in libsegtools.a libtracktools.a; do
  found="$(find "$AFNI_SRC/src" -name "$lib" -type f | head -1 || true)"

  if [ -n "$found" ] && [ "$found" != "$AFNI_SRC/src/$lib" ]; then
    echo "Copying $found -> $AFNI_SRC/src/$lib"
    cp -avL "$found" "$AFNI_SRC/src/$lib"
  fi

  if [ ! -f "$AFNI_SRC/src/$lib" ]; then
    lname="${lib#lib}"
    lname="${lname%.a}"
    echo "ERROR: required archive missing: $AFNI_SRC/src/$lib"
    echo "SUMA link line requires -l${lname}, but the archive does not exist."
    exit 1
  fi

  ls -lh "$AFNI_SRC/src/$lib"
done

build_libglws_direct() {
  echo "==== build SUMA local libGLws.a ===="
  cd "$AFNI_SRC/src/SUMA"

  rm -f libGLws.a

  if make -f SUMA_Makefile libGLws.a \
      "INSTALLDIR=./linux_openmp_64" \
      "MRI_SHARED=" \
      "SUMA_MDEFS=-DSUMA_GL_NO_CHECK_FRAME_BUFFER" \
      "SUMA_INCLUDE_PATH=$SUMA_INCLUDE_PATH" \
      "SUMA_LINK_PATH=$SUMA_LINK_PATH" \
      "SUMA_LINK_LIB=-lGLU -lGL ${SUMA_X11_LIBS}" \
      "SUMA_BIN_ARCHIVE=SUMA_Linux.tar" \
      "SUMA_GLIB_VER=-2.0" \
      "RANLIB=/usr/bin/ranlib" \
      "NETPBMDIR=/usr/include/netpbm" \
      "MAKE=make" \
      "CC=$COMMON_CC" \
      "RM=/bin/rm -f" \
      "CEXTRA=-Wcomment -Wformat -DUSE_TRACING -DHAVE_XDBE -DDONT_USE_XTDESTROY -D_GNU_SOURCE -DREPLACE_XT" \
      "MV=/bin/mv -f" \
      "CP=/bin/cp -f" \
      "CPU_TYPE=x86_64" \
      "TAR=/bin/tar" \
      "MKDIR=/bin/mkdir"
  then
    echo "libGLws.a built via SUMA_Makefile"
  else
    echo "SUMA_Makefile libGLws.a target failed; trying manual GLw_local archive"

    rm -f GLw_local/*.o libGLws.a

    shopt -s nullglob
    any=0
    for c in GLw_local/*.c; do
      any=1
      "$CC_BIN" -O2 -m64 -fPIC \
        -I. -IGLw_local -I/usr/include \
        -c "$c" -o "${c%.c}.o"
    done
    shopt -u nullglob

    if [ "$any" = "0" ]; then
      echo "ERROR: no GLw_local/*.c files found for manual libGLws.a build"
      exit 1
    fi

    ar rcs libGLws.a GLw_local/*.o
    /usr/bin/ranlib libGLws.a
  fi

  test -f libGLws.a
  ls -lh libGLws.a
}

build_libglws_direct

echo "==== build only required SUMA command-line targets ===="
cd "$AFNI_SRC/src/SUMA"

for b in 3dSkullStrip 3dSeg; do
  echo "==== building SUMA/$b via SUMA_Makefile ===="

  if make -f SUMA_Makefile "$b" \
      "INSTALLDIR=./linux_openmp_64" \
      "MRI_SHARED=" \
      "SUMA_MDEFS=-DSUMA_GL_NO_CHECK_FRAME_BUFFER" \
      "SUMA_INCLUDE_PATH=$SUMA_INCLUDE_PATH" \
      "SUMA_LINK_PATH=$SUMA_LINK_PATH" \
      "SUMA_LINK_LIB=$SUMA_LINK_LIB" \
      "SUMA_BIN_ARCHIVE=SUMA_Linux.tar" \
      "SUMA_GLIB_VER=-2.0" \
      "RANLIB=/usr/bin/ranlib" \
      "NETPBMDIR=/usr/include/netpbm" \
      "MAKE=make" \
      "CC=$COMMON_CC" \
      "RM=/bin/rm -f" \
      "CEXTRA=-Wcomment -Wformat -DUSE_TRACING -DHAVE_XDBE -DDONT_USE_XTDESTROY -D_GNU_SOURCE -DREPLACE_XT" \
      "MV=/bin/mv -f" \
      "CP=/bin/cp -f" \
      "CPU_TYPE=x86_64" \
      "TAR=/bin/tar" \
      "MKDIR=/bin/mkdir" \
      2>&1 | tee "$AFNI_OUT/audit/make_suma_${b}.log"
  then
    echo "$b OK"
  else
    echo "$b" | tee -a "$AFNI_OUT/audit/suma_build_failures.txt"
  fi
done

echo "==== SUMA target build products ===="
ls -lh "$AFNI_SRC/src/SUMA/3dSkullStrip" "$AFNI_SRC/src/SUMA/3dSeg" 2>/dev/null || true

if [ -s "$AFNI_OUT/audit/suma_build_failures.txt" ]; then
  echo "WARNING: some SUMA targets failed:"
  cat "$AFNI_OUT/audit/suma_build_failures.txt"
fi
EOF

cat > "$SCRIPTS/09_package.sh" <<'EOF'
set -euo pipefail
cd "$AFNI_SRC/src"

rm -rf "$AFNI_OUT"
mkdir -p "$AFNI_OUT/bin" "$AFNI_OUT/utils" "$AFNI_OUT/lib" "$AFNI_OUT/lib/dri" "$AFNI_OUT/audit"

cat > /work/package_bins.txt <<'EOF_BINS'
3dinfo
3dcalc
3drefit
3dTshift
3dDespike
3dvolreg
3dAllineate
3dZcat
3dUnifize
3dSkullStrip
3dAutobox
3dCM
3dWarp
3dWarpDrive
3dZeropad
3dfractionize
3dresample
3dSeg
3dQwarp
3dNwarpApply
3dAutomask
3dmask_tool
3dTstat
3dBrickStat
3dBlurInMask
3dDetrend
3dBandpass
3dbucket
3dTcat
3dLocalstat
3daxialize
3dcopy
3ddot
3drename
3dAttribute
3dnewid
3ddup
3dEmpty
1dcat
nifti_tool
cat_matvec
ccalc
adwarp
Vecwarp
align_epi_anat.py
@Align_Centers
@auto_tlrc
@global_parse
EOF_BINS

: > "$AFNI_OUT/audit/missing_bins.txt"

while read -r b; do
  [ -z "$b" ] && continue
  f="$(find "$AFNI_SRC/src" "$AFNI_SRC/src/SUMA" "$AFNI_SRC" -type f -name "$b" -perm /111 2>/dev/null | head -1 || true)"
  if [ -n "$f" ]; then
    cp -avL "$f" "$AFNI_OUT/bin/"
  else
    echo "$b" | tee -a "$AFNI_OUT/audit/missing_bins.txt"
  fi
done < /work/package_bins.txt

for helper in \
  align_epi_anat.py @Align_Centers @auto_tlrc \
  @AfniEnv afni_base.py afni_util.py lib_afni1D.py option_list.py ask_me.py
do
  f="$(find "$AFNI_SRC/src" -type f -name "$helper" -perm /111 2>/dev/null | head -1 || true)"
  [ -n "$f" ] && cp -avL "$f" "$AFNI_OUT/bin/" || true
done


echo "==== build and package upstream dcm2niix from source ===="

build_dcm2niix_from_source() {
  local ref="${DCM2NIIX_REF:-v1.0.20250505}"
  local tmp="/work/dcm2niix_srcbuild"
  local tarball="$tmp/dcm2niix-${ref}.tar.gz"
  local srcdir
  local exe

  rm -rf "$tmp"
  mkdir -p "$tmp" "$AFNI_OUT/utils"

  echo "dcm2niix ref: $ref"
  echo "$ref" > "$AFNI_OUT/audit/dcm2niix_ref.txt"

  curl -L --fail --retry 3 --retry-delay 2 \
    "https://github.com/rordenlab/dcm2niix/archive/refs/tags/${ref}.tar.gz" \
    -o "$tarball" || {
      echo "ERROR: could not download dcm2niix source tarball for ref $ref"
      echo "Tried: https://github.com/rordenlab/dcm2niix/archive/refs/tags/${ref}.tar.gz"
      exit 1
    }

  tar -xzf "$tarball" -C "$tmp"

  srcdir="$(find "$tmp" -maxdepth 1 -type d -name 'dcm2niix-*' | head -1 || true)"
  if [ -z "$srcdir" ] || [ ! -d "$srcdir" ]; then
    echo "ERROR: dcm2niix source directory not found after extraction"
    find "$tmp" -maxdepth 2 -type d -print
    exit 1
  fi

  # Recent CMake releases removed compatibility with very old cmake_minimum_required()
  # declarations. The dcm2niix build uses nested CMake configure steps, so passing
  # -DCMAKE_POLICY_VERSION_MINIMUM only to the top-level configure is not enough.
  # Patch the vendored CMake helper files in the extracted source before configure.
  find "$srcdir" -type f \( -name 'ucm.cmake' -o -name 'CMakeLists.txt' \) -print0 \
    | xargs -0 sed -i -E \
      's/cmake_minimum_required\([[:space:]]*VERSION[[:space:]]+[0-9]+(\.[0-9]+)*[[:space:]]*\)/cmake_minimum_required(VERSION 3.5)/g'

  echo "==== dcm2niix cmake_minimum_required audit ====" \
    | tee "$AFNI_OUT/audit/dcm2niix_cmake_policy_patch.txt"
  grep -R "cmake_minimum_required" "$srcdir" \
    | tee -a "$AFNI_OUT/audit/dcm2niix_cmake_policy_patch.txt" || true

  rm -rf "$tmp/build" "$tmp/install"
  mkdir -p "$tmp/build" "$tmp/install"

  # dcm2niix is intentionally built as a standalone user utility and folded into
  # runtime/utils, not runtime/bin. activate_meica may expose runtime/utils to the
  # user's PATH, while AFNI runtime/bin remains scoped to meica.py / _meica_*.sh.
  cmake -S "$srcdir" -B "$tmp/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$tmp/install" \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DZLIB_IMPLEMENTATION=Cloudflare \
    -DUSE_OPENJPEG=OFF

  cmake --build "$tmp/build" --parallel "$(nproc)"

  exe="$(find "$tmp/build" "$tmp/install" -type f -name dcm2niix -perm /111 2>/dev/null | head -1 || true)"
  if [ -z "$exe" ]; then
    echo "ERROR: dcm2niix executable not produced"
    find "$tmp" -maxdepth 5 -type f -name '*dcm2niix*' -print
    exit 1
  fi

  cp -avL "$exe" "$AFNI_OUT/utils/dcm2niix"
  chmod +x "$AFNI_OUT/utils/dcm2niix"

  "$AFNI_OUT/utils/dcm2niix" -h >/tmp/dcm2niix_help.txt 2>&1 || {
    echo "ERROR: dcm2niix smoke test failed"
    cat /tmp/dcm2niix_help.txt || true
    exit 1
  }

  "$AFNI_OUT/utils/dcm2niix" -h 2>&1 | head -40 > "$AFNI_OUT/audit/dcm2niix_help.txt" || true
  sha256sum "$AFNI_OUT/utils/dcm2niix" > "$AFNI_OUT/audit/dcm2niix_sha256sum.txt"
  file "$AFNI_OUT/utils/dcm2niix" > "$AFNI_OUT/audit/dcm2niix_file.txt"
}

build_dcm2niix_from_source

find "$AFNI_OUT/bin" "$AFNI_OUT/utils" -type f -exec sh -c \
  'file "$1" | grep -q ELF && strip "$1" || true' sh {} \;

echo "==== recursive dependency bundling ===="

: > "$AFNI_OUT/audit/bundled_libs.txt"
: > "$AFNI_OUT/audit/unbundled_core_libs.txt"
: > "$AFNI_OUT/audit/recursive_ldd.txt"

is_core_abi_lib() {
  local base
  base="$(basename "$1")"

  case "$base" in
    ld-linux-x86-64.so.*|libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|libutil.so.*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

copy_dep_lib() {
  local lib="$1"
  local base
  local dest

  [ -n "$lib" ] || return 0
  [ -e "$lib" ] || return 0

  base="$(basename "$lib")"
  dest="$AFNI_OUT/lib/$base"

  if is_core_abi_lib "$base"; then
    echo "Leaving system ABI lib unbundled: $lib" >> "$AFNI_OUT/audit/unbundled_core_libs.txt"
    return 0
  fi

  rm -f "$dest"
  cp -avL "$lib" "$dest" | tee -a "$AFNI_OUT/audit/bundled_libs.txt" || true
}

scan_elf_deps_once() {
  local f="$1"

  [ -e "$f" ] || return 0

  if ! file "$f" | grep -q ELF; then
    return 0
  fi

  echo "---- $f ----" >> "$AFNI_OUT/audit/recursive_ldd.txt"
  ldd "$f" >> "$AFNI_OUT/audit/recursive_ldd.txt" 2>&1 || true

  ldd "$f" 2>/dev/null \
    | awk '/=> \// {print $3}' \
    | while read -r dep; do
        copy_dep_lib "$dep"
      done
}

for f in "$AFNI_OUT/bin/"* "$AFNI_OUT/utils/"*; do
  [ -e "$f" ] || continue
  scan_elf_deps_once "$f"
done

echo "==== bundle Mesa software rasterizer only: swrast_dri.so ===="

SWRAST_SRC=""

for d in /usr/lib64/dri /usr/lib/x86_64-linux-gnu/dri; do
  if [ -f "$d/swrast_dri.so" ]; then
    SWRAST_SRC="$d/swrast_dri.so"
    break
  fi
done

if [ -z "$SWRAST_SRC" ]; then
  echo "ERROR: could not find swrast_dri.so"
  exit 1
fi

rm -f "$AFNI_OUT/lib/dri/swrast_dri.so"
cp -avL "$SWRAST_SRC" "$AFNI_OUT/lib/dri/swrast_dri.so"

find "$AFNI_OUT/lib/dri" -maxdepth 1 -type f -print \
  > "$AFNI_OUT/audit/bundled_dri_drivers.txt" || true

echo "==== explicitly bundle RHEL Mesa LLVM runtime, if present ===="
for lib in \
  /usr/lib64/libLLVM-7-rhel.so* \
  /lib64/libLLVM-7-rhel.so*
do
  if [ -e "$lib" ]; then
    base="$(basename "$lib")"
    rm -f "$AFNI_OUT/lib/$base"
    cp -avL "$lib" "$AFNI_OUT/lib/$base" | tee -a "$AFNI_OUT/audit/bundled_libs.txt" || true
  fi
done

for pass in 1 2 3 4 5; do
  echo "==== recursive dependency pass $pass ===="
  before="$(find "$AFNI_OUT/lib" -maxdepth 2 -type f | wc -l)"

  for f in "$AFNI_OUT/lib/"*.so* "$AFNI_OUT/lib/dri/"*.so; do
    [ -e "$f" ] || continue
    scan_elf_deps_once "$f"
  done

  after="$(find "$AFNI_OUT/lib" -maxdepth 2 -type f | wc -l)"
  [ "$before" = "$after" ] && break
done

echo "==== DRI payload audit ===="
find "$AFNI_OUT/lib/dri" -maxdepth 1 -type f -print | sort \
  > "$AFNI_OUT/audit/dri_payload.txt"

n_dri="$(find "$AFNI_OUT/lib/dri" -maxdepth 1 -type f | wc -l)"
if [ "$n_dri" -ne 1 ] || [ ! -f "$AFNI_OUT/lib/dri/swrast_dri.so" ]; then
  echo "ERROR: expected exactly one DRI driver: swrast_dri.so"
  cat "$AFNI_OUT/audit/dri_payload.txt"
  exit 1
fi

echo "==== set rpaths without requiring global LD_LIBRARY_PATH ===="

for f in "$AFNI_OUT/bin/"* "$AFNI_OUT/utils/"*; do
  [ -e "$f" ] || continue
  if file "$f" | grep -q ELF; then
    patchelf --force-rpath --set-rpath "\$ORIGIN/../lib" "$f" || true
  fi
done

for f in "$AFNI_OUT/lib/"*.so*; do
  [ -e "$f" ] || continue
  if file "$f" | grep -q ELF; then
    patchelf --force-rpath --set-rpath "\$ORIGIN" "$f" || true
  fi
done

for f in "$AFNI_OUT/lib/dri/"*.so; do
  [ -e "$f" ] || continue
  if file "$f" | grep -q ELF; then
    patchelf --force-rpath --set-rpath "\$ORIGIN/.." "$f" || true
  fi
done

cat > "$AFNI_OUT/activate_meica_afni" <<'EOF_WRAP'
#!/usr/bin/env bash
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="$HERE/bin:$PATH"
export AFNI_PLUGINPATH="$HERE/bin"
export AFNI_ATLAS_PATH="$HERE/bin:${AFNI_ATLAS_PATH:-}"
export AFNI_NOMOTD=YES

# Use bundled Mesa software rasterizer only.
export LIBGL_DRIVERS_PATH="$HERE/lib/dri"
export MESA_LOADER_DRIVER_OVERRIDE=swrast
export LIBGL_ALWAYS_SOFTWARE=1

# Avoid global library-path pollution. Binaries and bundled libs use RPATH.
# export LD_LIBRARY_PATH="$HERE/lib:${LD_LIBRARY_PATH:-}"
EOF_WRAP
chmod +x "$AFNI_OUT/activate_meica_afni"

echo "==== download and package AFNI standard templates ===="

TEMPLATE_TMP="/work/template_fetch"
rm -rf "$TEMPLATE_TMP"
mkdir -p "$TEMPLATE_TMP"

TEMPLATE_URLS=(
  "https://afni.nimh.nih.gov/pub/dist/tgz/atlases_latest.tgz"
  "https://afni.nimh.nih.gov/pub/dist/tgz/suma_MNI152_2009.tgz"
  "https://afni.nimh.nih.gov/pub/dist/tgz/suma_MNI_N27.tgz"
  "https://afni.nimh.nih.gov/pub/dist/tgz/suma_TT_N27.tgz"
  "https://afni.nimh.nih.gov/pub/dist/tgz/linux_openmp_64.tgz"
)

download_and_extract_templates() {
  local url="$1"
  local archive
  local outdir
  archive="$TEMPLATE_TMP/$(basename "$url")"
  outdir="$TEMPLATE_TMP/extract_$(basename "$url" | tr '.-' '__')"

  echo "---- trying template source: $url ----"

  if ! curl -L --fail --retry 3 --retry-delay 2 "$url" -o "$archive"; then
    echo "WARNING: could not download $url"
    return 0
  fi

  mkdir -p "$outdir"

  if tar -tzf "$archive" >/dev/null 2>&1; then
    tar -xzf "$archive" -C "$outdir" || true
  else
    echo "WARNING: downloaded file is not a readable tgz: $archive"
  fi
}

for url in "${TEMPLATE_URLS[@]}"; do
  download_and_extract_templates "$url"
done

find_template_file() {
  local name="$1"
  find "$TEMPLATE_TMP" -type f -name "$name" | head -1 || true
}

copy_if_found() {
  local src="$1"
  local dst="$2"

  if [ -n "$src" ] && [ -f "$src" ]; then
    echo "Copying template asset:"
    echo "  $src"
    echo "  -> $dst"
    cp -avL "$src" "$dst"
    return 0
  fi

  return 1
}

copy_afni_dataset_prefix() {
  local prefix="$1"
  local copied=0
  local f

  while IFS= read -r f; do
    [ -f "$f" ] || continue
    cp -avL "$f" "$AFNI_OUT/bin/"
    copied=1
  done < <(
    find "$TEMPLATE_TMP" -type f \( \
      -name "${prefix}+tlrc.HEAD" \
      -o -name "${prefix}+tlrc.BRIK" \
      -o -name "${prefix}+tlrc.BRIK.gz" \
      -o -name "${prefix}.nii" \
      -o -name "${prefix}.nii.gz" \
    \) | sort
  )

  if [ "$copied" = "0" ]; then
    echo "WARNING: could not find AFNI dataset/template prefix: $prefix"
    return 1
  fi

  return 0
}

copy_afni_dataset_prefix "TT_N27" || true
copy_afni_dataset_prefix "MNI_caez_N27" || true

MNI152_SRC="$(find_template_file MNI152_2009_template.nii.gz)"
copy_if_found "$MNI152_SRC" "$AFNI_OUT/bin/MNI152_2009_template.nii.gz" || {
  echo "WARNING: could not find MNI152_2009_template.nii.gz"
}

echo "==== verify required template assets ===="

: > "$AFNI_OUT/audit/template_missing.txt"

if [ ! -f "$AFNI_OUT/bin/MNI152_2009_template.nii.gz" ]; then
  echo "MNI152_2009_template.nii.gz" | tee -a "$AFNI_OUT/audit/template_missing.txt"
fi

if [ ! -f "$AFNI_OUT/bin/TT_N27+tlrc.HEAD" ] && [ ! -f "$AFNI_OUT/bin/TT_N27.nii.gz" ]; then
  echo "TT_N27" | tee -a "$AFNI_OUT/audit/template_missing.txt"
fi

if [ ! -f "$AFNI_OUT/bin/MNI_caez_N27+tlrc.HEAD" ] && [ ! -f "$AFNI_OUT/bin/MNI_caez_N27.nii.gz" ]; then
  echo "MNI_caez_N27" | tee -a "$AFNI_OUT/audit/template_missing.txt"
fi

if [ -s "$AFNI_OUT/audit/template_missing.txt" ]; then
  echo "ERROR: required template assets missing:"
  cat "$AFNI_OUT/audit/template_missing.txt"
  exit 1
fi

echo "==== generate autoboxed template targets ===="

make_autoboxed_template() {
  local input="$1"
  local output="$2"

  echo "Autoboxing template:"
  echo "  input:  $input"
  echo "  output: $output"

  (
    cd "$AFNI_OUT/bin"

    env -u LD_LIBRARY_PATH \
      LIBGL_DRIVERS_PATH="$AFNI_OUT/lib/dri" \
      MESA_LOADER_DRIVER_OVERRIDE=swrast \
      LIBGL_ALWAYS_SOFTWARE=1 \
      ./3dAutobox -overwrite -prefix "$output" "$input"
  )

  test -f "$AFNI_OUT/bin/$output"

  env -u LD_LIBRARY_PATH \
    "$AFNI_OUT/bin/3dinfo" "$AFNI_OUT/bin/$output" >/dev/null
}

make_autoboxed_template \
  "MNI152_2009_template.nii.gz" \
  "MNI152_2009_template_ab.nii.gz"

if [ -f "$AFNI_OUT/bin/TT_N27+tlrc.HEAD" ]; then
  make_autoboxed_template \
    "TT_N27+tlrc" \
    "TT_N27_ab.nii.gz"
else
  make_autoboxed_template \
    "TT_N27.nii.gz" \
    "TT_N27_ab.nii.gz"
fi

if [ -f "$AFNI_OUT/bin/MNI_caez_N27+tlrc.HEAD" ]; then
  make_autoboxed_template \
    "MNI_caez_N27+tlrc" \
    "MNI_caez_N27_ab.nii.gz"
else
  make_autoboxed_template \
    "MNI_caez_N27.nii.gz" \
    "MNI_caez_N27_ab.nii.gz"
fi

echo "==== template package audit ===="

: > "$AFNI_OUT/audit/template_manifest.txt"

for f in \
  "$AFNI_OUT/bin/TT_N27"* \
  "$AFNI_OUT/bin/MNI_caez_N27"* \
  "$AFNI_OUT/bin/MNI152_2009_template"*
do
  [ -e "$f" ] || continue
  ls -lh "$f" | tee -a "$AFNI_OUT/audit/template_manifest.txt"
done

sha256sum \
  "$AFNI_OUT/bin/TT_N27"* \
  "$AFNI_OUT/bin/MNI_caez_N27"* \
  "$AFNI_OUT/bin/MNI152_2009_template"* \
  > "$AFNI_OUT/audit/template_sha256sums.txt" 2>/dev/null || true

echo "==== dangling symlink audit ===="

find "$AFNI_OUT/lib" "$AFNI_OUT/lib/dri" -xtype l -print \
  > "$AFNI_OUT/audit/dangling_symlinks.txt" || true

if [ -s "$AFNI_OUT/audit/dangling_symlinks.txt" ]; then
  echo "ERROR: dangling symlinks found in runtime lib directories:"
  cat "$AFNI_OUT/audit/dangling_symlinks.txt"
  exit 1
fi

: > "$AFNI_OUT/audit/ldd_all_post_bundle.txt"

for f in "$AFNI_OUT/bin/"* "$AFNI_OUT/utils/"* "$AFNI_OUT/lib/"*.so* "$AFNI_OUT/lib/dri/"*.so; do
  [ -e "$f" ] || continue
  if file "$f" | grep -q ELF; then
    echo "---- $f ----" >> "$AFNI_OUT/audit/ldd_all_post_bundle.txt"
    ldd "$f" >> "$AFNI_OUT/audit/ldd_all_post_bundle.txt" 2>&1 || true
  fi
done

grep -R "not found" "$AFNI_OUT/audit/ldd_all_post_bundle.txt" > "$AFNI_OUT/audit/not_found.txt" || true
grep -R "libGL\|libGLU\|libGLw\|libXm\|libX11\|libXt\|libXmu\|libXi\|libdrm\|LLVM\|Mesa" \
  "$AFNI_OUT/audit/ldd_all_post_bundle.txt" \
  > "$AFNI_OUT/audit/mesa_x11_llvm_libs.txt" || true

echo "==== forbidden core ABI libraries accidentally bundled? ===="
find "$AFNI_OUT/lib" -maxdepth 1 -type f \
  \( -name 'libc.so*' -o -name 'libpthread.so*' -o -name 'libdl.so*' -o -name 'libm.so*' -o -name 'librt.so*' -o -name 'ld-linux*' \) \
  -print > "$AFNI_OUT/audit/forbidden_core_abi_bundled.txt" || true

if [ -s "$AFNI_OUT/audit/forbidden_core_abi_bundled.txt" ]; then
  echo "ERROR: forbidden glibc/core ABI libraries were bundled:"
  cat "$AFNI_OUT/audit/forbidden_core_abi_bundled.txt"
  exit 1
fi

echo "==== dynamic libgomp dependency audit: hard fail ===="

: > "$AFNI_OUT/audit/dynamic_libgomp_users.txt"

for f in "$AFNI_OUT/bin/"* "$AFNI_OUT/utils/"*; do
  [ -e "$f" ] || continue
  if file "$f" | grep -q ELF; then
    if readelf -d "$f" 2>/dev/null | grep -q 'libgomp'; then
      echo "$f" | tee -a "$AFNI_OUT/audit/dynamic_libgomp_users.txt"
      readelf -d "$f" | grep libgomp | tee -a "$AFNI_OUT/audit/dynamic_libgomp_users.txt"
    fi
  fi
done

if [ -s "$AFNI_OUT/audit/dynamic_libgomp_users.txt" ]; then
  echo "ERROR: dynamic libgomp dependencies remain in packaged binaries:"
  cat "$AFNI_OUT/audit/dynamic_libgomp_users.txt"
  echo
  echo "OpenMP policy for this runtime is static libgomp.a only."
  exit 1
fi

echo "==== runtime resolution audit ===="

: > "$AFNI_OUT/audit/runtime_resolution_failures.txt"
: > "$AFNI_OUT/audit/runtime_resolution_all.txt"

is_allowed_system_resolution() {
  local path="$1"
  local base
  base="$(basename "$path")"

  case "$base" in
    ld-linux-x86-64.so.*|libc.so.*|libm.so.*|libdl.so.*|libpthread.so.*|librt.so.*|libresolv.so.*|libutil.so.*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

audit_one_binary_resolution() {
  local exe="$1"

  echo "---- $exe ----" >> "$AFNI_OUT/audit/runtime_resolution_all.txt"

  ldd "$exe" 2>&1 | tee -a "$AFNI_OUT/audit/runtime_resolution_all.txt" \
    | awk '/=> \// {print $1, $3} /^\// {print $1, $1}' \
    | while read -r name path; do
        [ -n "$path" ] || continue

        case "$path" in
          "$AFNI_OUT/lib/"*|"$AFNI_OUT/lib/dri/"*)
            ;;
          /lib/*|/lib64/*|/usr/lib/*|/usr/lib64/*)
            if is_allowed_system_resolution "$path"; then
              :
            else
              echo "$exe : $name => $path" | tee -a "$AFNI_OUT/audit/runtime_resolution_failures.txt"
            fi
            ;;
        esac
      done
}

for b in 3dSkullStrip 3dSeg adwarp 3dDespike 3dAutobox; do
  if [ -x "$AFNI_OUT/bin/$b" ]; then
    audit_one_binary_resolution "$AFNI_OUT/bin/$b"
  fi
done
if [ -x "$AFNI_OUT/utils/dcm2niix" ]; then
  audit_one_binary_resolution "$AFNI_OUT/utils/dcm2niix"
fi

if [ -s "$AFNI_OUT/audit/runtime_resolution_failures.txt" ]; then
  echo "ERROR: non-core libraries are resolving to host system paths:"
  cat "$AFNI_OUT/audit/runtime_resolution_failures.txt"
  exit 1
fi

echo "==== explicit loader smoke tests ===="

: > "$AFNI_OUT/audit/smoke_tests.txt"
: > "$AFNI_OUT/audit/smoke_failures.txt"

for b in adwarp 3dSkullStrip 3dSeg 3dDespike 3dAutobox 3dinfo; do
  if [ -x "$AFNI_OUT/bin/$b" ]; then
    echo "---- $b -help ----" >> "$AFNI_OUT/audit/smoke_tests.txt"
    if ! env -u LD_LIBRARY_PATH \
      LIBGL_DRIVERS_PATH="$AFNI_OUT/lib/dri" \
      MESA_LOADER_DRIVER_OVERRIDE=swrast \
      LIBGL_ALWAYS_SOFTWARE=1 \
      "$AFNI_OUT/bin/$b" -help >> "$AFNI_OUT/audit/smoke_tests.txt" 2>&1
    then
      echo "$b" | tee -a "$AFNI_OUT/audit/smoke_failures.txt"
    fi
  fi
done
if [ -x "$AFNI_OUT/utils/dcm2niix" ]; then
  echo "---- dcm2niix -h ----" >> "$AFNI_OUT/audit/smoke_tests.txt"
  if ! env -u LD_LIBRARY_PATH "$AFNI_OUT/utils/dcm2niix" -h >> "$AFNI_OUT/audit/smoke_tests.txt" 2>&1; then
    echo "dcm2niix" | tee -a "$AFNI_OUT/audit/smoke_failures.txt"
  fi
fi

if [ -s "$AFNI_OUT/audit/smoke_failures.txt" ]; then
  echo "ERROR: explicit smoke test failures:"
  cat "$AFNI_OUT/audit/smoke_failures.txt"
  exit 1
fi

echo "==== broader packaged ELF loader smoke test, warning-only ===="

: > "$AFNI_OUT/audit/loader_smoke_all.txt"
: > "$AFNI_OUT/audit/loader_smoke_failures.txt"

for f in "$AFNI_OUT/bin/"* "$AFNI_OUT/utils/"*; do
  [ -e "$f" ] || continue

  if ! file "$f" | grep -q ELF; then
    continue
  fi

  b="$(basename "$f")"
  echo "---- $b ----" >> "$AFNI_OUT/audit/loader_smoke_all.txt"

  if "$f" -help >> "$AFNI_OUT/audit/loader_smoke_all.txt" 2>&1; then
    :
  elif "$f" --help >> "$AFNI_OUT/audit/loader_smoke_all.txt" 2>&1; then
    :
  else
    echo "$b" | tee -a "$AFNI_OUT/audit/loader_smoke_failures.txt"
  fi
done

if [ -s "$AFNI_OUT/audit/loader_smoke_failures.txt" ]; then
  echo "WARNING: some packaged binaries failed broad loader/startup smoke test:"
  cat "$AFNI_OUT/audit/loader_smoke_failures.txt"
fi

cp -avL /work/afni_git_revision.txt "$AFNI_OUT/audit/" 2>/dev/null || true

tar -C /work/runtime -czf /work/meica-afni-runtime.tar.gz meica-afni-runtime
ls -lh /work/meica-afni-runtime.tar.gz

echo
echo "==== package audit summary ===="
echo "Missing bins:"
cat "$AFNI_OUT/audit/missing_bins.txt" || true
echo
echo "Template manifest:"
cat "$AFNI_OUT/audit/template_manifest.txt" || true
echo
echo "Template missing:"
cat "$AFNI_OUT/audit/template_missing.txt" || true
echo
echo "Not found libraries:"
cat "$AFNI_OUT/audit/not_found.txt" || true
echo
echo "Forbidden core ABI libraries bundled:"
cat "$AFNI_OUT/audit/forbidden_core_abi_bundled.txt" || true
echo
echo "Dangling symlinks:"
cat "$AFNI_OUT/audit/dangling_symlinks.txt" || true
echo
echo "Dynamic libgomp users:"
cat "$AFNI_OUT/audit/dynamic_libgomp_users.txt" || true
echo
echo "Runtime resolution failures:"
cat "$AFNI_OUT/audit/runtime_resolution_failures.txt" || true
echo
echo "Explicit smoke failures:"
cat "$AFNI_OUT/audit/smoke_failures.txt" || true
echo
echo "Broad smoke failures:"
cat "$AFNI_OUT/audit/loader_smoke_failures.txt" || true
echo
echo "Mesa/X11/LLVM-linked libs:"
cat "$AFNI_OUT/audit/mesa_x11_llvm_libs.txt" || true
EOF

echo "==== RUN 00_packages ===="
bash "$SCRIPTS/00_packages.sh" 2>&1 | tee "$LOGS/00_packages.log"

run_stage 01_static_deps
run_stage 02_afni_source
run_stage 03_afni_makefile
run_stage 04_afni_libs
run_stage 05_afni_bins
run_stage 06_suma_preflight
run_stage 07_targeted_fixes
run_stage 08_suma_bins

rm -f "$MARKERS/09_package.done"
run_stage 09_package

echo
echo "DONE inside container."
echo "Runtime: /work/runtime/meica-afni-runtime"
echo "Tarball: /work/meica-afni-runtime.tar.gz"
INNER

chmod +x "$ROOT/run_inside.sh"

docker rm -f "$CID" >/dev/null 2>&1 || true

docker run \
  --name "$CID" \
  --security-opt apparmor=unconfined \
  -v "$ROOT:/work" \
  -e AFNI_BRANCH="$AFNI_BRANCH" \
  -e DCM2NIIX_REF="$DCM2NIIX_REF" \
  "$IMAGE" \
  bash /work/run_inside.sh

echo
echo "Built or resumed:"
echo "  $ROOT/runtime/meica-afni-runtime"
echo "  $ROOT/meica-afni-runtime.tar.gz"
echo
echo "Fresh run:"
echo "  rm -rf $ROOT"
echo "  bash $0"
echo
echo "Useful reruns:"
echo "  rerun Makefile + AFNI bins + targeted fixes + SUMA + package:"
echo "    rm -f $ROOT/.done/03_afni_makefile.done $ROOT/.done/04_afni_libs.done $ROOT/.done/05_afni_bins.done $ROOT/.done/07_targeted_fixes.done $ROOT/.done/08_suma_bins.done $ROOT/.done/09_package.done"
echo "    bash $0"
echo
echo "  rerun package only:"
echo "    rm -f $ROOT/.done/09_package.done"
echo "    bash $0"
