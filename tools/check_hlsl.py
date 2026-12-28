"""Compile each translated Metal entry point with the Windows D3D11 compiler."""
import ctypes as c
import json
import sys
from pathlib import Path

def method(blob, index, result):
    table = c.cast(blob, c.POINTER(c.POINTER(c.c_void_p))).contents
    return c.WINFUNCTYPE(result, c.c_void_p)(table[index])(blob)

def check(path, name, stage):
    data = path.read_bytes()
    target = {"vertex": b"vs_5_0", "fragment": b"ps_5_0", "kernel": b"cs_5_0"}[stage]
    code, err = c.c_void_p(), c.c_void_p()
    try:
        hr = compile_shader(data, c.c_size_t(len(data)), None, None, None, name.encode(),
                            target, 1 << 15, 0, c.byref(code), c.byref(err))
        if hr < 0:
            print(name, c.string_at(method(err, 3, c.c_void_p)).decode(errors="replace")[:240] if err else hex(hr))
            return False
        return bool(code)
    finally:
        for blob in (code, err):
            if blob:
                method(blob, 2, c.c_ulong)

if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: check_hlsl.py CACHE_DIR [CACHE_DIR ...]")
    compile_shader = c.WinDLL("d3dcompiler_47.dll").D3DCompile
    failed = False
    for folder in map(Path, sys.argv[1:]):
        functions = json.loads((folder / "library.json").read_text())["functions"]
        passed = sum(check(folder / (n + ".hlsl"), n, stage) for n, stage in functions.items())
        print(folder.name, passed, "/", len(functions))
        failed |= not functions or passed != len(functions)
    sys.exit(int(failed))
