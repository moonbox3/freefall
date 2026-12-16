#include <stdbool.h>
#include <stdint.h>
typedef struct FFSession FFSession;
FFSession *ff_new(void);
void ff_free(FFSession *);
// Command events require a matching command ID and basis seq. A delta is
// read-only and may repeat before ready. End is scoped to the same seq.
// 0 begin, 1 ready, 2 consume, 3 end, 4 cancel all, 5 observe, 6 contains,
// 7 delta. Display generation changes retain only frameless (seq 0) commands.
bool ff_transition(FFSession *, uint8_t event, uint32_t seq, uint64_t generation, const char *command);
