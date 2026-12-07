#ifndef LIBERTTY_LUA_H
#define LIBERTTY_LUA_H

/// Lua's registry pseudo-index (LUA_REGISTRYINDEX).
int libertty_lua_registry(void);

/// The index of closure upvalue `i` (lua_upvalueindex(i)).
int libertty_lua_upvalue(int i);

#endif
