#ifndef SERENA_CALLOC_H_
#define SERENA_CALLOC_H_

#include <stdbool.h>
#include <stdint.h>

typedef struct SerenaHeapStats {
  uint64_t blocks_in_use;
  uint64_t bytes_in_use;
  uint64_t resident_bytes;
  bool has_block_counter;
  bool has_byte_counter;
} SerenaHeapStats;

SerenaHeapStats serena_read_heap_stats(void);
uint64_t serena_read_process_rss_bytes(void);
void serena_black_box_u64(uint64_t value);

#endif /* SERENA_CALLOC_H_ */
