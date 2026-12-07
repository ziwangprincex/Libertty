// Not part of Lua: the two pseudo-indices Swift needs from Lua's C API, as
// functions — their macros (lua.h) don't cross into Swift. A vendored file is
// untouched; this one sits beside them.
#include "lua.h"

int libertty_lua_registry(void) { return LUA_REGISTRYINDEX; }

int libertty_lua_upvalue(int i) { return lua_upvalueindex(i); }
