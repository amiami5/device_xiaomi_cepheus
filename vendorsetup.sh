#
# Build and install llvm-clang (clang + lld) into ../toolchains/llvm-clang
# (sibling of the ROM top directory) if not already present.
#
# Override the base location with CEPHEUS_TOOLCHAIN_DIR (default: <top>/../toolchains).
# Set CEPHEUS_SKIP_LLVM_BUILD=1 to skip automatic building.
#

_cepheus_resolve_tool() {
    local cmd="$1"
    local fallback="$2"
    if command -v "${cmd}" >/dev/null 2>&1; then
        command -v "${cmd}"
        return 0
    fi
    if [ -n "${fallback}" ] && [ -x "${fallback}" ]; then
        echo "${fallback}"
        return 0
    fi
    return 1
}

cepheus_setup_llvm_clang() {
    local top
    top="$(gettop)"
    local cache_dir="${CEPHEUS_TOOLCHAIN_DIR:-$(dirname "${top}")/toolchains}"
    local src_dir="${cache_dir}/llvm-project"
    local build_dir="${src_dir}/build"
    local install_dir="${cache_dir}/llvm-clang"
    local llvm_rev="f42c87ba2c70219b1f4ad1f031a5b6a1ea6603fb"

    if [ -x "${install_dir}/bin/clang" ] && [ -x "${install_dir}/bin/ld.lld" ]; then
        return 0
    fi

    if [ "${CEPHEUS_SKIP_LLVM_BUILD:-0}" = "1" ]; then
        echo "cepheus: skipping llvm-clang build (CEPHEUS_SKIP_LLVM_BUILD=1)"
        return 0
    fi

    local cmake_bin ninja_bin python3_bin
    if ! command -v git >/dev/null 2>&1; then
        echo "cepheus: missing required tool 'git' to build llvm-clang" >&2
        return 1
    fi
    cmake_bin="$(_cepheus_resolve_tool cmake "${top}/prebuilts/cmake/linux-x86/bin/cmake")" || {
        echo "cepheus: missing required tool 'cmake' to build llvm-clang" >&2
        return 1
    }
    ninja_bin="$(_cepheus_resolve_tool ninja "${top}/prebuilts/build-tools/linux-x86/bin/ninja")" || {
        echo "cepheus: missing required tool 'ninja' to build llvm-clang" >&2
        return 1
    }
    python3_bin="$(_cepheus_resolve_tool python3 "${top}/prebuilts/build-tools/path/linux-x86/python3")" || {
        echo "cepheus: missing required tool 'python3' to build llvm-clang" >&2
        return 1
    }

    if [ -z "${CC:-}" ] && ! command -v cc >/dev/null 2>&1 && ! command -v gcc >/dev/null 2>&1 && ! command -v clang >/dev/null 2>&1; then
        echo "cepheus: missing host C compiler (install build-essential or clang) to build llvm-clang" >&2
        return 1
    fi
    if [ -z "${CXX:-}" ] && ! command -v c++ >/dev/null 2>&1 && ! command -v g++ >/dev/null 2>&1 && ! command -v clang++ >/dev/null 2>&1; then
        echo "cepheus: missing host C++ compiler (install build-essential or clang) to build llvm-clang" >&2
        return 1
    fi

    mkdir -p "${cache_dir}" || return 1

    if [ ! -d "${src_dir}/.git" ]; then
        echo "cepheus: fetching llvm-project (${llvm_rev}) to ${src_dir}"
        mkdir -p "${src_dir}" || return 1
        git -C "${src_dir}" init -q || return 1
        git -C "${src_dir}" remote add origin https://github.com/llvm/llvm-project.git || return 1
        if ! git -C "${src_dir}" fetch --depth 1 origin "${llvm_rev}"; then
            echo "cepheus: failed to fetch llvm-project" >&2
            rm -rf "${src_dir}"
            return 1
        fi
        git -C "${src_dir}" checkout -q FETCH_HEAD || return 1
    fi

    echo "cepheus: configuring llvm-clang in ${build_dir}"
    "${cmake_bin}" -S "${src_dir}/llvm" -B "${build_dir}" -G Ninja \
        -DCMAKE_MAKE_PROGRAM="${ninja_bin}" \
        -DPython3_EXECUTABLE="${python3_bin}" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX="${install_dir}" \
        -DLLVM_ENABLE_PROJECTS="clang;lld" \
        -DLLVM_TARGETS_TO_BUILD="AArch64;ARM;X86" \
        -DLLVM_ENABLE_ASSERTIONS=OFF || return 1

    echo "cepheus: building llvm-clang (this may take a while on first run)"
    "${cmake_bin}" --build "${build_dir}" -j"$(nproc)" || return 1

    echo "cepheus: installing llvm-clang to ${install_dir}"
    "${cmake_bin}" --install "${build_dir}" || return 1
}

# Apply the patches in patches/<path>/ on top of the shared HAL/framework trees
# (hardware/qcom-caf/sm8250/*, frameworks/opt/telephony, packages/modules/Nfc, ...).
# Every change is guarded by device/config conditions (or is a universal bug fix)
# so other devices are unaffected.
# Patches are checked against the current working tree via a temporary index so
# non-overlapping patches from other device trees (e.g. pipa) can coexist safely.
cepheus_apply_patches() {
    local top pdir rel repo tmp_base tmp_work f i j n k ok
    local -a patches
    top="$(gettop)"
    pdir="${top}/device/xiaomi/cepheus/patches"
    tmp_base="$(mktemp)"
    tmp_work="$(mktemp)"

    for rel in \
        hardware/qcom-caf/sm8250/display \
        hardware/qcom-caf/sm8250/audio \
        hardware/qcom-caf/sm8250/media \
        frameworks/opt/telephony \
        packages/apps/AxionParts \
        packages/modules/Nfc \
        axion_sdk \
        system/logging \
        vendor/xiaomi/miuicamera-cepheus; do
        repo="${top}/${rel}"
        [ -e "${repo}/.git" ] || continue
        [ -d "${pdir}/${rel}" ] || continue

        patches=()
        for f in "${pdir}/${rel}"/*.patch; do
            [ -f "${f}" ] && patches+=("${f}")
        done
        n=${#patches[@]}
        [ "${n}" -gt 0 ] || continue

        # Snapshot current working tree (tracked edits + any untracked files referenced by patches)
        rm -f "${tmp_base}"
        GIT_INDEX_FILE="${tmp_base}" git -C "${repo}" read-tree HEAD || continue
        GIT_INDEX_FILE="${tmp_base}" git -C "${repo}" add -u || continue
        local path
        while IFS= read -r path; do
            if [ -n "${path}" ] && [ -e "${repo}/${path}" ]; then
                GIT_INDEX_FILE="${tmp_base}" git -C "${repo}" add -f -- "${path}" 2>/dev/null || true
            fi
        done < <(for f in "${patches[@]}"; do git apply --numstat "${f}" 2>/dev/null | cut -f3; done | sort -u)

        # Find highest k (0..n) such that patches[0..k-1] are already applied
        # and patches[k..n-1] apply cleanly on top of the current working tree.
        local split=-1
        for ((k = n; k >= 0; k--)); do
            ok=1
            if [ "${k}" -gt 0 ]; then
                cp -f "${tmp_base}" "${tmp_work}"
                for ((j = k - 1; j >= 0; j--)); do
                    if ! GIT_INDEX_FILE="${tmp_work}" git -C "${repo}" apply --cached --reverse "${patches[${j}]}" 2>/dev/null; then
                        ok=0
                        break
                    fi
                done
            fi
            if [ "${ok}" -eq 1 ] && [ "${k}" -lt "${n}" ]; then
                cp -f "${tmp_base}" "${tmp_work}"
                for ((i = k; i < n; i++)); do
                    if ! GIT_INDEX_FILE="${tmp_work}" git -C "${repo}" apply --cached "${patches[${i}]}" 2>/dev/null; then
                        ok=0
                        break
                    fi
                done
            fi
            if [ "${ok}" -eq 1 ]; then
                split="${k}"
                break
            fi
        done

        if [ "${split}" -eq "${n}" ]; then
            continue
        fi
        if [ "${split}" -lt 0 ]; then
            echo "cepheus: failed to apply patches to ${rel} (conflict or upstream changed)" >&2
            continue
        fi

        for ((i = split; i < n; i++)); do
            git -C "${repo}" apply "${patches[${i}]}" || { rm -f "${tmp_base}" "${tmp_work}"; return 1; }
        done
        echo "cepheus: applied patches to ${rel}"
    done
    rm -f "${tmp_base}" "${tmp_work}"
}

cepheus_setup_llvm_clang
cepheus_apply_patches
unset -f _cepheus_resolve_tool cepheus_setup_llvm_clang cepheus_apply_patches
