#include "elf_parser.hpp"

#include <cstddef>
#include <cstdint>
#include <vector>

namespace {

// Make the parsed result observable so an optimizing compiler cannot discard
// successful and unsuccessful parser paths as unused work.
volatile std::uint64_t result_sink = 0;

} // namespace

extern "C" int LLVMFuzzerTestOneInput(const std::uint8_t *data,
                                      std::size_t size) {
  const std::vector<std::uint8_t> bytes(data, data + size);
  const auto result = elf_inspector::parse_elf_bytes(bytes);

  if (result) {
    result_sink = result_sink ^ result.file.header.entry_point ^
                  result.file.program_headers.size() ^
                  result.file.section_headers.size();
  } else {
    result_sink = result_sink ^ static_cast<std::uint64_t>(result.status) ^
                  result.message.size();
  }
  return 0;
}
