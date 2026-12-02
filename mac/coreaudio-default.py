"""Print the CoreAudio object id of the Mac's default output (or input) device.

    /usr/bin/python3 coreaudio-default.py output|input

PulseAudio's module-coreaudio-detect opens every device on the Mac and can hang
on a virtual one (Background Music did), so mac-audio.sh opens only the
default devices, by the ids this prints. Prints nothing for an input that is
a known virtual device.
"""
import ctypes
import ctypes.util
import struct
import sys

ca = ctypes.CDLL(ctypes.util.find_library("CoreAudio"))
cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))


def fourcc(s):
    return struct.unpack(">I", s.encode())[0]


class Address(ctypes.Structure):
    _fields_ = [("selector", ctypes.c_uint32), ("scope", ctypes.c_uint32), ("element", ctypes.c_uint32)]


ca.AudioObjectGetPropertyData.argtypes = [ctypes.c_uint32, ctypes.POINTER(Address), ctypes.c_uint32,
                                          ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32), ctypes.c_void_p]
cf.CFStringGetCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
cf.CFRelease.argtypes = [ctypes.c_void_p]

SYSTEM = 1
GLOBAL = fourcc("glob")


def default_device(kind):
    addr = Address(fourcc("dOut" if kind == "output" else "dIn "), GLOBAL, 0)
    dev = ctypes.c_uint32(0)
    size = ctypes.c_uint32(4)
    if ca.AudioObjectGetPropertyData(SYSTEM, ctypes.byref(addr), 0, None, ctypes.byref(size), ctypes.byref(dev)):
        return None
    return dev.value


def name_of(dev):
    addr = Address(fourcc("lnam"), GLOBAL, 0)
    ref = ctypes.c_void_p()
    size = ctypes.c_uint32(ctypes.sizeof(ref))
    if ca.AudioObjectGetPropertyData(dev, ctypes.byref(addr), 0, None, ctypes.byref(size), ctypes.byref(ref)):
        return ""
    buf = ctypes.create_string_buffer(256)
    cf.CFStringGetCString(ref, buf, 256, 0x08000100)
    cf.CFRelease(ref)
    return buf.value.decode()


VIRTUAL = ("Background Music", "BlackHole", "Soundflower", "Loopback", "Multi-Output", "Aggregate")

if __name__ == "__main__":
    kind = sys.argv[1] if len(sys.argv) > 1 else "output"
    dev = default_device(kind)
    if dev:
        name = name_of(dev)
        if kind == "input" and name.startswith(VIRTUAL):
            sys.exit(0)
        print(dev, name, sep="\t")
