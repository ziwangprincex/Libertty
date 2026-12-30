#ifndef LIBERTTY_LUA_H
#define LIBERTTY_LUA_H
#include <stddef.h>

/// Lua's registry pseudo-index (LUA_REGISTRYINDEX).
int libertty_lua_registry(void);

/// The index of closure upvalue `i` (lua_upvalueindex(i)).
int libertty_lua_upvalue(int i);

/// Resident init.lua. All potentially throwing Lua calls stay inside C.
typedef struct libertty_script libertty_script;
libertty_script *libertty_script_new(void);
void libertty_script_free(libertty_script *script);
/// Returns a borrowed UTF-8 result or error until the next call or free.
const char *libertty_script_call(libertty_script *script, const char *operation,
    const char *name, const char *text, size_t length, const char *session,
    double timestamp, int *success, size_t *result_length);

#endif
