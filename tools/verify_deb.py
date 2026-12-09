#!/usr/bin/env python3
"""verify_deb.py -- inspect a jailbreak .deb without dpkg.

Checks the things that actually decide whether a roothide package installs and
works on device:

  * control metadata: Package / Version / Architecture / Depends
  * payload layout: every component present, paths root-relative
  * each Mach-O: architectures, dylib load commands, roothide linkage
    (@loader_path/.jbroot), ad-hoc code signature presence
  * entitlements embedded in the companion app (platform-application and
    no-sandbox, without which it cannot reach the jbroot)

Usage:
    python3 tools/verify_deb.py dist/foo.deb [--expect-package NAME]
                                    [--expect-arch iphoneos-arm64e]

Exit code 0 = all checks passed, 1 = at least one failed check.
"""

from __future__ import annotations

import argparse
import gzip
import io
import lzma
import os
import struct
import sys
import tarfile
import zlib

# ---------------------------------------------------------------------------
# ar / deb
# ---------------------------------------------------------------------------

def read_ar(data: bytes) -> dict[str, bytes]:
    """Parse a System V / GNU ar archive. Returns {member name: bytes}."""
    if not data.startswith(b"!<arch>\n"):
        raise ValueError("not an ar archive (bad global header)")
    members: dict[str, bytes] = {}
    off = 8
    longnames: list[str] = []
    while off + 60 <= len(data):
        hdr = data[off:off + 60]
        name_raw = hdr[0:16].decode("ascii", "replace").strip()
        size = int(hdr[48:58].decode("ascii").strip())
        body = data[off + 60: off + 60 + size]
        off += 60 + size + (size & 1)

        if name_raw == "//":                       # GNU long-name table
            longnames = body.decode("ascii", "replace").split("\n")
            continue
        if name_raw in ("/", "/SYM64/", "__.SYMDEF"):
            continue
        if name_raw.startswith("/") and name_raw[1:].isdigit():
            # "/0" style reference into the long-name table (with or without
            # the trailing slash GNU appends).
            name = longnames[int(name_raw[1:])].rstrip("/")
        else:
            name = name_raw.rstrip("/")
        members[name] = body
    return members


def decompress(name: str, blob: bytes) -> bytes:
    if name.endswith(".gz"):
        return gzip.GzipFile(fileobj=io.BytesIO(blob)).read()
    if name.endswith(".xz"):
        return lzma.decompress(blob)
    if name.endswith(".lzma"):
        return lzma.LZMAFile(io.BytesIO(blob)).read()
    if name.endswith(".zst"):
        raise ValueError("zstd payload not supported by this checker")
    if name.endswith(".tar"):
        return blob
    raise ValueError(f"unknown compression for {name}")


def tar_members(blob: bytes) -> dict[str, bytes]:
    out: dict[str, bytes] = {}
    with tarfile.open(fileobj=io.BytesIO(blob), mode="r:") as tf:
        for m in tf.getmembers():
            if not m.isfile():
                continue
            f = tf.extractfile(m)
            if f is not None:
                out[m.name.lstrip("./")] = f.read()
    return out


# ---------------------------------------------------------------------------
# Mach-O
# ---------------------------------------------------------------------------

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF

LC_LOAD_DYLIB = 0x0C
LC_ID_DYLIB = 0x0D
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_LAZY_LOAD_DYLIB = 0x20
LC_REEXPORT_DYLIB = 0x8000001F
LC_RPATH = 0x8000001C
LC_CODE_SIGNATURE = 0x1D

DYLIB_CMDS = {
    LC_LOAD_DYLIB: "load",
    LC_ID_DYLIB: "id",
    LC_LOAD_WEAK_DYLIB: "weak",
    LC_LAZY_LOAD_DYLIB: "lazy",
    LC_REEXPORT_DYLIB: "reexport",
}

CPU_TYPES = {
    12: "arm",
    0x0100000C: "arm64",
    0x0100000C | 0x00000002: "arm64e",
}

CS_ADHOC = 0x00000002
CS_MAGIC_ENTITLEMENTS = 0xFADE7171


def _lc_string(blob: bytes, cmd_off: int, cmd_size: int) -> str:
    """dylib_command: uint32 name_offset from cmd start."""
    (name_off,) = struct.unpack_from("<I", blob, cmd_off + 8)
    start = cmd_off + name_off
    end = blob.find(b"\0", start, cmd_off + cmd_size)
    if end < 0:
        end = cmd_off + cmd_size
    return blob[start:end].decode("utf-8", "replace")


def thin_info(blob: bytes) -> dict:
    (magic,) = struct.unpack_from("<I", blob, 0)
    if magic != MH_MAGIC_64:
        raise ValueError(f"not a 64-bit Mach-O (magic {magic:#x})")
    cputype, cpusubtype, _filetype, ncmds, _sizeofcmds, _flags, _res = \
        struct.unpack_from("<iiIIIII", blob, 4)
    if cputype == 0x0100000C and cpusubtype == 2:
        arch = "arm64e"
    elif cputype == 0x0100000C:
        arch = "arm64"
    else:
        arch = CPU_TYPES.get(cputype, f"cpu{cputype:#x}")

    dylibs: list[tuple[str, str]] = []
    rpaths: list[str] = []
    signed = False
    cs_off = cs_size = 0

    off = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", blob, off)
        if cmdsize < 8:
            break
        if cmd in DYLIB_CMDS:
            dylibs.append((DYLIB_CMDS[cmd], _lc_string(blob, off, cmdsize)))
        elif cmd == LC_RPATH:
            (path_off,) = struct.unpack_from("<I", blob, off + 8)
            start = off + path_off
            end = blob.find(b"\0", start, off + cmdsize)
            rpaths.append(blob[start:end if end > 0 else off + cmdsize]
                          .decode("utf-8", "replace"))
        elif cmd == LC_CODE_SIGNATURE:
            signed = True
            cs_off, cs_size = struct.unpack_from("<II", blob, off + 8)
        off += cmdsize

    ent = None
    cs_flags = 0
    if signed and cs_off and cs_off + 12 <= len(blob):
        (cd_magic,) = struct.unpack_from(">I", blob, cs_off)
        # CodeDirectory: magic(4) length(4) version(4) flags(4) ...
        if cd_magic == 0xFADE0C02:
            (_ln, _ver, cs_flags) = struct.unpack_from(">III", blob, cs_off + 4)
        # Walk the superblob for the entitlements slot.
        sb_end = min(len(blob), cs_off + cs_size)
        p = cs_off
        if struct.unpack_from(">I", blob, p)[0] == 0xFADE0CC0:   # superblob
            (_m, _len, count) = struct.unpack_from(">III", blob, p)
            for i in range(count):
                slot, soff = struct.unpack_from(">II", blob, p + 12 + i * 8)
                if slot == 5 and p + soff + 8 <= sb_end:          # entitlements
                    (bmagic, blen) = struct.unpack_from(">II", blob, p + soff)
                    if bmagic == CS_MAGIC_ENTITLEMENTS:
                        raw = blob[p + soff + 8: p + soff + blen]
                        ent = raw.split(b"\0")[0].decode("utf-8", "replace")

    return {
        "arch": arch,
        "dylibs": dylibs,
        "rpaths": rpaths,
        "signed": signed,
        "adhoc": bool(cs_flags & CS_ADHOC),
        "entitlements": ent,
    }


def macho_infos(blob: bytes) -> list[dict]:
    if len(blob) < 8:
        raise ValueError("truncated")
    (be_magic,) = struct.unpack_from(">I", blob, 0)
    if be_magic in (FAT_MAGIC, FAT_MAGIC_64):
        (nfat,) = struct.unpack_from(">I", blob, 4)
        out = []
        step = 32 if be_magic == FAT_MAGIC_64 else 20
        for i in range(nfat):
            if be_magic == FAT_MAGIC_64:
                _cpu, _sub, off, size, _align, _res = struct.unpack_from(
                    ">iiQQII", blob, 8 + i * step)
            else:
                _cpu, _sub, off, size, _align = struct.unpack_from(
                    ">iiIII", blob, 8 + i * step)
            out.append(thin_info(blob[off:off + size]))
        return out
    return [thin_info(blob)]


# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

REQUIRED_PAYLOAD = [
    "Applications/WamBamVCam.app/WamBamVCam",
    "Library/MobileSubstrate/DynamicLibraries/WBFCVCamHost.dylib",
    "Library/MobileSubstrate/DynamicLibraries/WBFCVCamHost.plist",
    "Library/MobileSubstrate/DynamicLibraries/WBFCVCamClient.dylib",
    "Library/MobileSubstrate/DynamicLibraries/WBFCVCamSpring.dylib",
    "Library/PreferenceLoader/Preferences/WamBamVCam.plist",
]


class Report:
    def __init__(self) -> None:
        self.failures: list[str] = []
        self.lines: list[str] = []

    def ok(self, msg: str) -> None:
        self.lines.append(f"  PASS  {msg}")

    def bad(self, msg: str) -> None:
        self.failures.append(msg)
        self.lines.append(f"  FAIL  {msg}")

    def info(self, msg: str) -> None:
        self.lines.append(f"        {msg}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("deb")
    ap.add_argument("--expect-package", default=None)
    ap.add_argument("--expect-arch", default="iphoneos-arm64e")
    ap.add_argument("--expect-jailbreak-link", default="@loader_path/.jbroot")
    args = ap.parse_args()

    rep = Report()
    with open(args.deb, "rb") as fh:
        ar = read_ar(fh.read())

    if "debian-binary" not in ar:
        rep.bad("debian-binary missing -- not a .deb")
        print("\n".join(rep.lines))
        return 1

    ctrl_name = next(n for n in ar if n.startswith("control.tar"))
    data_name = next(n for n in ar if n.startswith("data.tar"))
    control = tar_members(decompress(ctrl_name, ar[ctrl_name]))
    payload = tar_members(decompress(data_name, ar[data_name]))

    raw_control = control.get("control", b"").decode("utf-8", "replace")
    fields: dict[str, str] = {}
    last = None
    for line in raw_control.splitlines():
        if line[:1] in (" ", "\t") and last:
            fields[last] += " " + line.strip()
        elif ": " in line:
            k, v = line.split(": ", 1)
            fields[k] = v
            last = k

    print(f"== {os.path.basename(args.deb)}")
    print(f"  Package      : {fields.get('Package')}")
    print(f"  Version      : {fields.get('Version')}")
    print(f"  Architecture : {fields.get('Architecture')}")
    print(f"  Depends      : {fields.get('Depends')}")
    print(f"  Recommends   : {fields.get('Recommends', '-')}")
    print(f"  Section      : {fields.get('Section')}")
    print(f"  Size         : {len(payload)} files, "
          f"{sum(len(v) for v in payload.values())} bytes")

    if args.expect_package and fields.get("Package") != args.expect_package:
        rep.bad(f"Package is {fields.get('Package')}, expected {args.expect_package}")
    else:
        rep.ok("package identity")
    if fields.get("Architecture") != args.expect_arch:
        rep.bad(f"Architecture is {fields.get('Architecture')}, "
                f"expected {args.expect_arch}")
    else:
        rep.ok(f"architecture {args.expect_arch}")

    depends = fields.get("Depends", "")
    if "libsandy" in depends:
        rep.bad("libsandy is a hard Depends (unresolvable on a bare roothide "
                "bootstrap; the tweak dlopens it, so it belongs in Recommends)")
    else:
        rep.ok("no hard libSandy dependency")
    if "ellekit" not in depends and "mobilesubstrate" not in depends:
        rep.bad("no injection-provider dependency (ellekit | mobilesubstrate)")
    else:
        rep.ok("injection provider declared")

    for path in payload:
        if path.startswith(("var/jb/", "./var/jb/")):
            rep.bad(f"payload is rootless-prefixed: {path}")
            break
    else:
        rep.ok("payload is root-relative (roothide vroot layout)")

    for want in REQUIRED_PAYLOAD:
        if want in payload:
            rep.ok(f"payload: {want}")
        else:
            rep.bad(f"payload missing: {want}")

    # Injector filters
    for plist in ("Library/MobileSubstrate/DynamicLibraries/WBFCVCamHost.plist",
                  "Library/MobileSubstrate/DynamicLibraries/WBFCVCamSpring.plist"):
        body = payload.get(plist, b"").decode("utf-8", "replace")
        if "Filter" in body:
            rep.ok(f"filter present: {os.path.basename(plist)}")
        else:
            rep.bad(f"filter missing: {plist}")

    host = payload.get("Library/MobileSubstrate/DynamicLibraries/WBFCVCamHost.dylib")
    if host is None:
        print("\n".join(rep.lines))
        return 1

    print("\n-- Mach-O --")
    for name, blob in sorted(payload.items()):
        if not (name.endswith(".dylib") or name.endswith("/WamBamVCam")
                or name.endswith("WamBamVCamPrefs")):
            continue
        try:
            infos = macho_infos(blob)
        except ValueError as exc:
            rep.bad(f"{name}: unparseable Mach-O ({exc})")
            continue
        archs = ", ".join(i["arch"] for i in infos)
        signed = all(i["signed"] for i in infos)
        adhoc = all(i["adhoc"] for i in infos)
        print(f"  {name}")
        print(f"        arch={archs} signed={signed} adhoc={adhoc}")
        for info in infos:
            for kind, dep in info["dylibs"]:
                if kind == "id":
                    continue
                print(f"        {kind:9s} {dep}")
            if info["rpaths"]:
                print(f"        rpath     {', '.join(info['rpaths'])}")
        if not signed:
            rep.bad(f"{name}: unsigned (no LC_CODE_SIGNATURE)")
        if name.endswith("WBFCVCamHost.dylib"):
            deps = " ".join(d for i in infos for _k, d in i["dylibs"])
            if args.expect_jailbreak_link in deps:
                rep.ok("WBFCVCamHost links libroot through the jbroot path")
            else:
                rep.bad("WBFCVCamHost does not link through @loader_path/.jbroot")
            if "substrate" in deps:
                rep.ok("WBFCVCamHost links substrate/ellekit")
            ent = next((i["entitlements"] for i in infos if i["entitlements"]), None)
            if ent:
                print("        entitlements: " + ent.replace("\n", " ")[:160])

    app = payload.get("Applications/WamBamVCam.app/WamBamVCam")
    if app:
        try:
            infos = macho_infos(app)
            ent = next((i["entitlements"] for i in infos if i["entitlements"]), None)
            if ent and "platform-application" in ent:
                rep.ok("app signed with platform-application")
            else:
                rep.bad("app lacks platform-application entitlement")
            if ent and "no-sandbox" in ent:
                rep.ok("app signed with com.apple.private.security.no-sandbox")
            else:
                rep.bad("app lacks the no-sandbox entitlement")
        except ValueError as exc:
            rep.bad(f"app Mach-O: {exc}")

    print("\n-- result --")
    print("\n".join(rep.lines))
    if rep.failures:
        print(f"\n{len(rep.failures)} check(s) failed")
        return 1
    print("\nall checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
