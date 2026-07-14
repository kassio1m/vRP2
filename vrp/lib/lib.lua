local lib = {}

-- Lua standard libraries
lib.math = math
lib.table = table
lib.string = string
lib.os = os
lib.coroutine = coroutine
lib.debug = debug
lib.io = io
lib.package = package
lib.bit32 = bit32 or {}
lib.jit = jit
lib.utf8 = utf8

-- utility functions
lib.maxn = table.maxn

-- ox_lib integration to avoid conflicts
if _G.lib and _G.lib ~= lib then
    lib.ox = _G.lib
end

return lib