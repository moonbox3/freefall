#include <stdbool.h>
#include <stdint.h>
typedef struct FFSession FFSession;
FFSession *ff_new(void);
void ff_free(FFSession *);
bool ff_transition(FFSession *, uint8_t event, uint32_t seq, uint64_t generation, const char *command);
