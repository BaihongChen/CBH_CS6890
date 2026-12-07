# Honggfuzz Coverage-Guided Fuzzing Report

## Campaign status

This report records a completed **one-hour campaign**. The campaign ran for
3,601 seconds of actual execution time and `fuzz.sh` defaults to a 3,600-second
run.

## Fuzzing setup

### Environment

- Analysis date: December 7, 2026.
- Project revision: `fa3481426df417484f9adafca46e012d0e7e57e9`
  (`milestone 3`).
- Platform: Ubuntu 24.04.4 LTS, x86-64 Linux, kernel 6.17.0.
- Host resources: 24 logical CPUs; the campaign used 12 workers.
- Honggfuzz source revision: `01713bdad7307acea887517f2468b4a9961f9806`.
- Compiler: Clang/Clang++ 18.1.3.

Honggfuzz was built from its official repository after installing its documented
Ubuntu build dependencies (`binutils-dev`, `libunwind-dev`, and
`libblocksruntime-dev`). The configuration follows the official
[Honggfuzz usage documentation](https://github.com/google/honggfuzz/blob/master/docs/USAGE.md)
and [persistent fuzzing documentation](https://github.com/google/honggfuzz/blob/master/docs/PersistentFuzzing.md).

### Target and instrumentation

`fuzz_target.cpp` implements the persistent
`LLVMFuzzerTestOneInput(const uint8_t *, size_t)` interface and passes every
input directly to `parse_elf_bytes`. This is the primary untrusted-input surface
and avoids command startup and filesystem overhead, allowing many parser
executions in one process. Both successful and rejected results contribute to a
volatile sink so the compiler cannot discard parser work.

`fuzz.sh` builds the harness and `src/elf_parser.cpp` with Honggfuzz's
`hfuzz-clang++` wrapper. The wrapper supplies software coverage feedback, and
the build additionally uses:

```text
-std=c++17 -O1 -g -fsanitize=address
-fno-omit-frame-pointer -fno-optimize-sibling-calls
```

`HFUZZ_CC_ASAN=1` is also set for the wrapper. The script verifies the resulting
binary contains both ASan and sanitizer-coverage symbols before starting. The
ASan runtime enables immediate abort, leak detection, stack-use-after-return
detection, and symbolization. These settings follow the official
[Clang AddressSanitizer documentation](https://clang.llvm.org/docs/AddressSanitizer.html).

The campaign used persistent, compile-time-instrumented coverage feedback, a
two-second per-input timeout, a 65,536-byte maximum input, 12 workers, and an ELF
dictionary containing magic bytes, ELF64 identity fields, header sizes, section
types, and common section names. Generated coverage inputs and raw findings are
kept in a new ignored `build/fuzzing/run-XXXXXX/` directory for each run, so the
submitted initial corpus remains unchanged.

### Initial corpus

The 14 committed seeds in `fuzzing/corpus/` are materialized from Milestone 3
test definitions by `generate_corpus.py`. They deliberately represent different
parser states rather than only valid files:

- valid minimal ELF64, complete tables, a table ending exactly at EOF, extended
  numbering, and an out-of-file `SHT_NOBITS` range;
- truncated header, plain text, ELF32, and big-endian identification;
- maximum program offset, out-of-range segment bytes, wrong section-name table
  type, an unterminated section name, and section-count multiplication overflow.

All 14 seeds were replayed successfully under ASan before fuzzing began.

Run a one-hour campaign from a clean checkout, with Honggfuzz and its
compiler wrapper on `PATH`, using:

```bash
./fuzzing/fuzz.sh
```

The one-hour campaign in this report used:

```bash
HONGGFUZZ_BIN=/tmp/honggfuzz-m4-ETtilI/honggfuzz/honggfuzz \
HFUZZ_CXX=/tmp/honggfuzz-m4-ETtilI/honggfuzz/hfuzz_cc/hfuzz-clang++ \
FUZZ_SECONDS=3600 FUZZ_THREADS=12 ./fuzzing/fuzz.sh
```

## Fuzzing results

The completed campaign output directory was
`build/fuzzing/run-OR3Laz/`. Honggfuzz exited normally after reaching its time
limit.

| Metric | Result |
| --- | ---: |
| Start | 2026-12-07 15:12:47 MST |
| End | 2026-12-07 16:12:48 MST |
| Actual elapsed time | 3,601 seconds |
| Worker threads | 12 |
| Total executions | 406,649,387 |
| Average execution speed | 112,926 executions/second |
| Initial seeds | 14 |
| New coverage units | 241 |
| Final coverage corpus files | 259 |
| Honggfuzz branch coverage | 34% (178 of 512 guards) |
| Crashes | 0 |
| Timeouts | 0 |
| Slowest input | 77 ms |
| Peak reported RSS | 431 MiB |

The final Honggfuzz diagnostic evidence was:

```text
Summary iterations:406649387 time:3601 speed:112926 crashes_count:0
timeout_count:0 new_units_added:241 slowest_unit_ms:77 guard_nb:512
branch_coverage_percent:34 peak_rss_mb:431
```

The complete log contained no `ERROR: AddressSanitizer`,
`AddressSanitizer:DEADLYSIGNAL`, or `ERROR: LeakSanitizer` markers, and the raw
crash directory was empty. There were no Honggfuzz error or fatal messages.
Honggfuzz emitted one notice that the script had already supplied
`ASAN_OPTIONS`, plus normal performance warnings when workers that had slowed
from roughly 49 to 246--295 microseconds per execution restarted themselves.
Each such process exited with code 0 and resumed fuzzing; none was classified as
a crash or timeout.

As an additional verification step, all 259 final coverage-corpus inputs were
replayed individually with the ASan-instrumented target. Every replay exited
normally with no sanitizer diagnostic.

## Root causes and fixes

No crashes, ASan findings, leaks, hangs, or other confirmed defects were found
during this one-hour campaign. Therefore there were no findings to deduplicate,
no reproducing crash inputs to place in `fuzzing/crashes/`, and no project source
fixes were made for Milestone 4 at this stage. The empty crashes directory is
retained in Git with `.gitkeep` to preserve the required deliverable structure.

The absence of a finding is evidence only for the executions and configuration
recorded above; it does not establish that the parser is free of security
defects.

## Limitations

- Honggfuzz's reported 34% is instrumentation-guard branch coverage, not source
  line coverage. Unexecuted guards may include library, error, or rare ELF
  states, and the percentage is not proof of semantic completeness.
- Inputs were capped at 65,536 bytes. This exercises parser metadata and table
  logic well, but cannot represent large real-world executables or very large
  valid tables.
- The persistent harness targets `parse_elf_bytes`, so CLI argument handling,
  filesystem races, permissions, stream I/O, and report formatting are not
  fuzzed. Milestone 3 tests cover representative CLI and I/O failures.
- The initial corpus is field-directed but small. It does not include every
  valid ELF object type, every extended-numbering combination, or deeply varied
  real compiler outputs.
- The project intentionally supports only little-endian x86-64 ELF64. Other ELF
  classes, endianness, and architectures are rejection paths rather than fully
  parsed formats.
- ASan detects runtime memory-safety failures on executed paths. It does not by
  itself prove freedom from uninitialized reads, data races, logical errors,
  denial-of-service behavior outside configured limits, or incorrect ELF
  semantics.
