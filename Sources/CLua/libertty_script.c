// Private Lua state for liberttyd. Even argument creation can throw at the
// memory limit. Keep it inside lua_pcall, below the Swift stack frames.
#include "libertty_lua.h"
#include "lua.h"
#include "lualib.h"
#include "lauxlib.h"
#include <stdlib.h>
#include <string.h>

struct libertty_script {
    lua_State *state;
    size_t used;
    int dispatch;
};

static void *allocate(void *context, void *ptr, size_t old, size_t size) {
    libertty_script *script = context;
    if (!ptr) old = 0;  // Lua uses old for a type tag on new allocations.
    if (!size) {
        script->used -= old;
        free(ptr);
        return NULL;
    }
    if (size > (8 << 20) - (script->used - old)) return NULL;
    void *next = realloc(ptr, size);
    if (next) script->used = script->used - old + size;
    return next;
}

libertty_script *libertty_script_new(void) {
    libertty_script *script = calloc(1, sizeof(*script));
    if (!script) return NULL;
    script->state = lua_newstate(allocate, script);
    if (!script->state) {
        free(script);
        return NULL;
    }
    return script;
}

void libertty_script_free(libertty_script *script) {
    lua_close(script->state);
    free(script);
}

static void budget(lua_State *state, lua_Debug *debug) {
    (void)debug;
    luaL_error(state, "init.lua instruction limit exceeded");
}

static void libraries(lua_State *state) {
    const luaL_Reg allowed[] = {
        {"_G", luaopen_base}, {"string", luaopen_string}, {"table", luaopen_table},
        {"math", luaopen_math}, {"utf8", luaopen_utf8}, {NULL, NULL}
    };
    for (const luaL_Reg *lib = allowed; lib->name; lib++) {
        luaL_requiref(state, lib->name, lib->func, 1);
        lua_pop(state, 1);
    }
    // No external I/O, dynamic code, finalizers or trapping the budget error.
    const char *removed[] = {"load", "loadfile", "dofile", "print", "warn", "setmetatable",
                             "collectgarbage", "pcall", "xpcall", NULL};
    for (const char **field = removed; *field; field++) {
        lua_pushnil(state);
        lua_setglobal(state, *field);
    }
}

struct invocation {
    libertty_script *script;
    const char *operation, *name, *text, *session;
    size_t length;
    double timestamp;
};

static int invoke(lua_State *state) {
    struct invocation *call = lua_touserdata(state, 1);
    if (!strcmp(call->operation, "init")) {
        libraries(state);
        if (luaL_loadbufferx(state, call->name, strlen(call->name), "=libertty", "t") != LUA_OK ||
            luaL_loadbufferx(state, call->text, call->length, "@init.lua", "t") != LUA_OK)
            return lua_error(state);
        lua_call(state, 1, 1);  // prelude(init) returns a private dispatcher
        call->script->dispatch = luaL_ref(state, LUA_REGISTRYINDEX);
        lua_pushliteral(state, "");
    } else {
        lua_rawgeti(state, LUA_REGISTRYINDEX, call->script->dispatch);
        lua_pushstring(state, call->operation);
        lua_pushstring(state, call->name);
        lua_pushlstring(state, call->text, call->length);
        lua_pushstring(state, call->session);
        lua_pushnumber(state, call->timestamp);
        lua_call(state, 5, 1);
    }
    size_t length;
    luaL_checklstring(state, -1, &length);
    if (length > 65536) return luaL_error(state, "script output exceeds 64 KiB");
    return 1;
}

const char *libertty_script_call(libertty_script *script, const char *operation,
    const char *name, const char *text, size_t length, const char *session,
    double timestamp, int *success, size_t *result_length) {
    struct invocation call = {script, operation, name, text, session, length, timestamp};
    lua_State *state = script->state;
    lua_settop(state, 0);
    lua_pushcfunction(state, invoke);
    lua_pushlightuserdata(state, &call);
    lua_sethook(state, budget, LUA_MASKCOUNT, 250000);
    *success = lua_pcall(state, 1, 1, 0) == LUA_OK;
    lua_sethook(state, NULL, 0, 0);
    if (lua_type(state, -1) != LUA_TSTRING) return NULL;
    return lua_tolstring(state, -1, result_length);
}
