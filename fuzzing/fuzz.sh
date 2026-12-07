#!/usr/bin/env bash

set -euo pipefail

readonly project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly fuzzing_dir="${project_dir}/fuzzing"
readonly corpus_dir="${fuzzing_dir}/corpus"

duration_seconds="${FUZZ_SECONDS:-3600}"
available_cpus="$(nproc)"
default_threads=$((available_cpus > 1 ? available_cpus / 2 : 1))
thread_count="${FUZZ_THREADS:-${default_threads}}"
max_file_size="${FUZZ_MAX_FILE_SIZE:-65536}"
case_timeout="${FUZZ_CASE_TIMEOUT:-2}"

for value in "${duration_seconds}" "${thread_count}" "${max_file_size}" "${case_timeout}"; do
    if [[ ! "${value}" =~ ^[1-9][0-9]*$ ]]; then
        echo "Fuzzing numeric settings must be positive integers: ${value}" >&2
        exit 1
    fi
done

find_tool() {
    local override="$1"
    local command_name="$2"
    if [[ -n "${override}" ]]; then
        if [[ ! -x "${override}" ]]; then
            echo "Tool is not executable: ${override}" >&2
            return 1
        fi
        printf '%s\n' "${override}"
        return 0
    fi
    command -v "${command_name}" || {
        echo "Required tool not found: ${command_name}" >&2
        return 1
    }
}

readonly honggfuzz_bin="$(find_tool "${HONGGFUZZ_BIN:-}" honggfuzz)"
readonly hfuzz_cxx="$(find_tool "${HFUZZ_CXX:-}" hfuzz-clang++)"

for tool in clang++ nproc nm tee date find; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        echo "Required tool not found: ${tool}" >&2
        exit 1
    fi
done

if [[ ! -d "${corpus_dir}" ]] ||
   ! find "${corpus_dir}" -maxdepth 1 -type f -name '*.seed' -print -quit | grep -q .; then
    echo "Initial seed corpus is missing from ${corpus_dir}" >&2
    exit 1
fi

mkdir -p "${project_dir}/build/fuzzing"
run_dir="$(mktemp -d "${project_dir}/build/fuzzing/run-XXXXXX")"
readonly run_dir
readonly target="${run_dir}/elf_parser_fuzz_target"
readonly workspace="${run_dir}/workspace"
readonly generated_corpus="${run_dir}/coverage-corpus"
readonly raw_crashes="${run_dir}/raw-crashes"
readonly analysis_log="${run_dir}/analysis.log"
readonly honggfuzz_log="${run_dir}/honggfuzz.log"
readonly report_file="${run_dir}/honggfuzz-report.txt"
readonly summary_file="${run_dir}/campaign_summary.txt"
mkdir -p "${workspace}" "${generated_corpus}" "${raw_crashes}"

# Work around a Clang installation that selects an incomplete libstdc++
# directory. On normal toolchains this compatibility flag remains empty.
gcc_install_flag=""
if [[ "$(clang++ -print-file-name=libstdc++.so)" == "libstdc++.so" ]] &&
   command -v g++ >/dev/null 2>&1; then
    gxx_libstdcpp="$(g++ -print-file-name=libstdc++.so)"
    if [[ "${gxx_libstdcpp}" != "libstdc++.so" && -f "${gxx_libstdcpp}" ]]; then
        gcc_install_flag="--gcc-install-dir=$(dirname "${gxx_libstdcpp}")"
    fi
fi

compile_flags=(
    -std=c++17
    -O1
    -g
    -fsanitize=address
    -fno-omit-frame-pointer
    -fno-optimize-sibling-calls
    -Wall
    -Wextra
    -Wpedantic
    -I "${project_dir}/src"
)
if [[ -n "${gcc_install_flag}" ]]; then
    compile_flags+=("${gcc_install_flag}")
fi

export HFUZZ_CC_ASAN=1
export ASAN_OPTIONS="halt_on_error=1:abort_on_error=1:detect_leaks=1:detect_stack_use_after_return=1:symbolize=1"
if command -v llvm-symbolizer >/dev/null 2>&1; then
    export ASAN_SYMBOLIZER_PATH="$(command -v llvm-symbolizer)"
fi

echo "Fuzzing output: ${run_dir}"
{
    echo "Honggfuzz: ${honggfuzz_bin}"
    echo "Compiler wrapper: ${hfuzz_cxx}"
    clang++ --version
    echo "Requested duration: ${duration_seconds} seconds"
    echo "Threads: ${thread_count}"
    echo "Maximum input size: ${max_file_size} bytes"
    echo "ASAN_OPTIONS=${ASAN_OPTIONS}"

    "${hfuzz_cxx}" "${compile_flags[@]}" \
        "${fuzzing_dir}/fuzz_target.cpp" \
        "${project_dir}/src/elf_parser.cpp" \
        -o "${target}"

    nm "${target}" >"${run_dir}/target-symbols.txt"
    if ! grep -q '__asan_init' "${run_dir}/target-symbols.txt"; then
        echo "ASan runtime was not linked into the fuzz target" >&2
        exit 1
    fi
    if ! grep -q '__sanitizer_cov_trace' "${run_dir}/target-symbols.txt"; then
        echo "Honggfuzz coverage instrumentation was not linked" >&2
        exit 1
    fi

    # Standalone replay verifies all seeds before the campaign starts.
    seed_count=0
    while IFS= read -r -d '' seed; do
        "${target}" "${seed}" >/dev/null 2>&1
        seed_count=$((seed_count + 1))
    done < <(find "${corpus_dir}" -maxdepth 1 -type f -name '*.seed' -print0 | sort -z)
    echo "Replayed ${seed_count} initial seeds successfully"

    start_epoch="$(date +%s)"
    start_iso="$(date --iso-8601=seconds)"
    echo "Campaign start: ${start_iso}"

    set +e
    "${honggfuzz_bin}" \
        --persistent \
        --verbose \
        --input "${corpus_dir}" \
        --output "${generated_corpus}" \
        --workspace "${workspace}" \
        --crashdir "${raw_crashes}" \
        --dict "${fuzzing_dir}/elf.dict" \
        --logfile "${honggfuzz_log}" \
        --report "${report_file}" \
        --run_time "${duration_seconds}" \
        --threads "${thread_count}" \
        --timeout "${case_timeout}" \
        --max_file_size "${max_file_size}" \
        -- "${target}"
    fuzz_status=$?
    set -e

    end_epoch="$(date +%s)"
    end_iso="$(date --iso-8601=seconds)"
    elapsed_seconds=$((end_epoch - start_epoch))
    crash_count="$(find "${raw_crashes}" -maxdepth 1 -type f | wc -l)"
    coverage_count="$(find "${generated_corpus}" -maxdepth 1 -type f | wc -l)"
    honggfuzz_summary="$(grep '^Summary iterations:' "${honggfuzz_log}" | tail -n 1 || true)"
    executions="unknown"
    reported_crashes="unknown"
    timeout_count="unknown"
    new_units="unknown"
    branch_coverage="unknown"
    if [[ "${honggfuzz_summary}" =~ iterations:([0-9]+) ]]; then
        executions="${BASH_REMATCH[1]}"
    fi
    if [[ "${honggfuzz_summary}" =~ crashes_count:([0-9]+) ]]; then
        reported_crashes="${BASH_REMATCH[1]}"
    fi
    if [[ "${honggfuzz_summary}" =~ timeout_count:([0-9]+) ]]; then
        timeout_count="${BASH_REMATCH[1]}"
    fi
    if [[ "${honggfuzz_summary}" =~ new_units_added:([0-9]+) ]]; then
        new_units="${BASH_REMATCH[1]}"
    fi
    if [[ "${honggfuzz_summary}" =~ branch_coverage_percent:([0-9.]+) ]]; then
        branch_coverage="${BASH_REMATCH[1]}"
    fi

    {
        echo "start=${start_iso}"
        echo "end=${end_iso}"
        echo "requested_seconds=${duration_seconds}"
        echo "elapsed_seconds=${elapsed_seconds}"
        echo "honggfuzz_exit_status=${fuzz_status}"
        echo "threads=${thread_count}"
        echo "initial_seeds=${seed_count}"
        echo "executions=${executions}"
        echo "reported_crashes=${reported_crashes}"
        echo "timeouts=${timeout_count}"
        echo "new_units_added=${new_units}"
        echo "branch_coverage_percent=${branch_coverage}"
        echo "coverage_corpus_files=${coverage_count}"
        echo "raw_crash_files=${crash_count}"
        echo "honggfuzz_summary=${honggfuzz_summary}"
    } >"${summary_file}"
    cat "${summary_file}"

    if [[ "${fuzz_status}" -ne 0 ]]; then
        echo "Honggfuzz exited with status ${fuzz_status}" >&2
        exit "${fuzz_status}"
    fi
} 2>&1 | tee "${analysis_log}"

echo "Fuzzing campaign completed."
echo "Summary: ${summary_file}"
echo "Honggfuzz log: ${honggfuzz_log}"
echo "Raw crashes: ${raw_crashes}"
