#!/bin/bash -e

# -----------------------------------------------------------------------------
#
# Package          : onnx
# Version          : v1.23.2
# Source repo      : https://github.com/onnx/onnx
# Tested on        : UBI:10.2
# Language         : Python
# Ci-Check         : True
# Script License   : Apache License, Version 2 or later
# Maintainer       : vrushanaik <vrusha.naik@ibm.com>
#
# Disclaimer: This script has been tested in root mode on given
# ==========  platform using the mentioned version of the package.
#             It may not work as expected with newer versions of the
#             package and/or distribution. In such case, please
#             contact "Maintainer" of this script.
#

# -----------------------------------------------------------------------------

set -e

PACKAGE_NAME=onnx
PACKAGE_VERSION=${1:-v1.23.2}
PACKAGE_VERSION="${PACKAGE_VERSION#v}"
PACKAGE_URL=https://github.com/onnx/onnx
CURRENT_DIR=$(pwd)
WHEEL_DIR="${CURRENT_DIR}/wheels"
mkdir -p "${WHEEL_DIR}"

NUMPY_VERSION="2.5.0"
ML_DTYPES_VERSION="0.6.0"
OPENBLAS_VERSION="0.3.34"
IBM_WHEELS="https://wheels.developerfirst.ibm.com/ppc64le/linux/+simple/"
IBM_WHEELS_HOST="wheels.developerfirst.ibm.com"

# ---------------------------------------------------------------------------
# System dependencies
# ---------------------------------------------------------------------------
yum install -y python3.14 python3.14-devel python3.14-pip \
    git gcc-toolset-15 gcc-toolset-15-gcc gcc-toolset-15-gcc-c++ \
    gcc-toolset-15-gcc-gfortran gcc-toolset-15-libatomic-devel \
    cmake ninja-build make \
    libatomic \
    pkg-config \
    openssl-devel libffi-devel zlib-devel \
    which curl tar

# UBI 10 dropped SCL — guard block
if [[ -f /opt/rh/gcc-toolset-15/enable ]]; then
    source /opt/rh/gcc-toolset-15/enable
elif [[ -d /opt/rh/gcc-toolset-15/root/usr/bin ]]; then
    export PATH="/opt/rh/gcc-toolset-15/root/usr/bin:$PATH"
    export LD_LIBRARY_PATH="/opt/rh/gcc-toolset-15/root/usr/lib64:$LD_LIBRARY_PATH"
else
    echo "ERROR: gcc-toolset-15 not found"
    exit 1
fi

echo "Using gcc:    $(gcc --version | head -1)"
echo "Using cmake:  $(cmake --version | head -1)"
echo "Using ninja:  $(ninja --version)"
echo "Using python: $(python3.14 --version)"

# ---------------------------------------------------------------------------
# Python build tools
# ---------------------------------------------------------------------------
python3.14 -m pip install --upgrade pip setuptools wheel build

# onnx 1.23.x requires protobuf==6.31.1 (build-system requirement in pyproject.toml, checked strictly when building with --no-isolation).
python3.14 -m pip install pytest parameterized onnxscript "meson-python>=0.18.0" "Cython>=3.0.6" meson ninja patchelf "numpy==${NUMPY_VERSION}" "protobuf==6.31.1"

# openblas 0.3.34, scipy 1.18.0, torch, onnxruntime, pillow — IBM wheels
python3.14 -m pip install \
    --trusted-host "${IBM_WHEELS_HOST}" \
    --extra-index-url "${IBM_WHEELS}" \
    --prefer-binary \
      "openblas==${OPENBLAS_VERSION}" \
      "scipy==1.18.0" \
      "torch==2.13.0" \
      "onnxruntime==1.26.0" \
      "pillow"

# OpenBLAS comes from the IBM wheel (openblas/{include,lib} + openblas.libs).
# The wheel's openblas.pc uses a relative prefix, so export paths directly.
OPENBLAS_PREFIX="$(python3.14 -m pip show -f openblas | awk '/^Location:/{print $2}')/openblas"
export LD_LIBRARY_PATH="${OPENBLAS_PREFIX}/lib:${LD_LIBRARY_PATH:-}"
export LIBRARY_PATH="${OPENBLAS_PREFIX}/lib:${LIBRARY_PATH:-}"
export CPATH="${OPENBLAS_PREFIX}/include:${CPATH:-}"
export CMAKE_PREFIX_PATH="${OPENBLAS_PREFIX}:${CMAKE_PREFIX_PATH:-}"
python3.14 -m pip show openblas | grep -i '^Version'

cd "${CURRENT_DIR}"

# ml_dtypes — 0.6.0 not on IBM index; build from source (scikit-build-core)
python3.14 -m pip install "scikit-build-core" "pybind11" "typing_extensions>=4.7.1"

ML_DTYPES_SDIST="https://files.pythonhosted.org/packages/12/72/307d7c4bd0600601c7133fba5cb78af7db968152951c1cd473abb1cda782/ml_dtypes-${ML_DTYPES_VERSION}.tar.gz"
python3.14 -m pip install --no-build-isolation "${ML_DTYPES_SDIST}"


# ---------------------------------------------------------------------------
# Download onnx 1.21.0 sdist from PyPI
# ---------------------------------------------------------------------------
SDIST_URL="https://files.pythonhosted.org/packages/source/o/onnx/onnx-${PACKAGE_VERSION}.tar.gz"
cd "${CURRENT_DIR}"
curl -sSL --fail -o "onnx-${PACKAGE_VERSION}.tar.gz" "${SDIST_URL}"
tar -xzf "onnx-${PACKAGE_VERSION}.tar.gz"
cd "onnx-${PACKAGE_VERSION}"

# ---------------------------------------------------------------------------
# Build onnx wheel
#
# ONNX_BUILD_CUSTOM_PROTOBUF=ON  — CMake fetches protobuf 31.1 (+ abseil)
#                                  via FetchContent; no system protobuf needed.
# USE_NINJA=1                    — use Ninja for faster parallel compilation.
# MAX_JOBS                       — parallelism cap.
# ---------------------------------------------------------------------------
export ONNX_BUILD_CUSTOM_PROTOBUF=ON
export USE_NINJA=1
export MAX_JOBS=$(nproc)

if ! python3.14 -m build --wheel --no-isolation --outdir="${WHEEL_DIR}"; then
    echo "------------------$PACKAGE_NAME:Build_fails-------------------------------------"
    echo "$PACKAGE_URL $PACKAGE_NAME"
    echo "$PACKAGE_NAME  |  $PACKAGE_URL | $PACKAGE_VERSION | GitHub | Fail |  Build_Fails"
    exit 1
fi

cp "${WHEEL_DIR}"/*.whl "${CURRENT_DIR}/" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Install built wheel
# ---------------------------------------------------------------------------
cd "${CURRENT_DIR}"
WHL=$(ls "${CURRENT_DIR}"/onnx-*.whl "${WHEEL_DIR}"/onnx-*.whl 2>/dev/null | head -1)
python3.14 -m pip install --no-build-isolation --no-deps --force-reinstall "${WHL}"

# ---------------------------------------------------------------------------
# run tests
# ---------------------------------------------------------------------------
cd "${CURRENT_DIR}/onnx-${PACKAGE_VERSION}"

if ! pytest --ignore=onnx/test/reference_evaluator_test.py --ignore=onnx/test/test_backend_reference.py --ignore=onnx/test/reference_evaluator_backend_test.py ; then
    echo "------------------$PACKAGE_NAME:Install_success_but_test_fails---------------------"
    echo "$PACKAGE_URL $PACKAGE_NAME"
    echo "$PACKAGE_NAME  |  $PACKAGE_URL | $PACKAGE_VERSION | GitHub | Fail |  Install_success_but_test_Fails"
else
    echo "------------------$PACKAGE_NAME:Install_&_test_both_success-------------------------"
    echo "$PACKAGE_URL $PACKAGE_NAME"
    echo "$PACKAGE_NAME  |  $PACKAGE_URL | $PACKAGE_VERSION | GitHub  | Pass |  Both_Install_and_Test_Success"
    exit 0
fi
