#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# lineage_hide - add_sus_lineage_hide.sh - hide LineageOS names from procfs path output.
#
# The change rewrites "lineage" (case-insensitive) to equal-length "_______"
# in the path strings that procfs prints to processes that SUSFS hides paths from:
#   - fs/proc/base.c: do_proc_readlink()  -> /proc/<pid>/fd/*, map_files/*
#   - fs/seq_file.c:  seq_file_path()     -> /proc/<pid>/maps, smaps, numa_maps
# Only the display string is rewritten in place; file access is not affected.
#
# With CONFIG_KSU_SUSFS the scrub gate matches SUSFS visibility:
#   - only processes flagged umounted by KernelSU (non-root-granted apps whose
#     "Umount modules" profile is enabled, plus isolated processes);
#   - root-granted apps (e.g. Termux), system processes and apps selected in
#     SUSFS sus_path_uid_filter (set_sus_path_uid_filter) are excluded.
# Without CONFIG_KSU_SUSFS it falls back to application UIDs (uid >= 10000).
#
# The feature is controlled by CONFIG_KSU_SUSFS_LINEAGE_HIDE, added under the
# "KernelSU - SUSFS" menu in KernelSU/kernel/Kconfig (depends on KSU_SUSFS,
# default y).  The same switch also gates the "-dirty" suffix suppression below.
#
# When enabled it also suppresses the "-dirty" suffix that
# scripts/setlocalversion appends when the kernel tree has uncommitted changes,
# so uname -r does not advertise local modifications.
#
# The patcher is semantic (anchors on functions, not line numbers) and
# idempotent, so it also works on trees with vendor or SUSFS modifications.
# Edited files are backed up next to the originals as *.lineage_hide.bak.
#
# Usage:
#   patchs/add_sus_lineage_hide.sh [--check|--revert] <kernel-dir>
set -eu

usage() {
    cat <<'EOF'
Usage: add_sus_lineage_hide.sh [--check|--revert] <kernel-dir>

  (no option)  apply the procfs scrub, dirty-suffix scrub and write the header
  --check      report whether the patch is fully applied; no changes
  --revert     remove the patch and the header

Examples:
  patchs/add_sus_lineage_hide.sh /path/to/kernel
  patchs/add_sus_lineage_hide.sh --check /path/to/kernel
  patchs/add_sus_lineage_hide.sh --revert /path/to/kernel

Rebuild and flash the kernel after applying.  Backups are written next to the
edited files as *.lineage_hide.bak.
EOF
}

MODE=apply
KDIR=
while [ $# -gt 0 ]; do
    case "$1" in
        --check) MODE=check ;;
        --revert) MODE=revert ;;
        -h|--help) usage; exit 0 ;;
        --*) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)
            if [ -n "$KDIR" ]; then
                echo "error: only one kernel directory may be given" >&2
                exit 2
            fi
            KDIR=$1
            ;;
    esac
    shift
done

if [ -z "$KDIR" ]; then
    usage >&2
    exit 2
fi
if [ ! -f "$KDIR/Makefile" ] || [ ! -d "$KDIR/include/linux" ]; then
    echo "error: '$KDIR' does not look like a kernel source tree" >&2
    exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
    echo "error: python3 is required to apply the patch" >&2
    exit 1
fi

python3 - "$MODE" "$KDIR" <<'PY'
import os
import re
import shutil
import sys

MODE = sys.argv[1]
KDIR = sys.argv[2].rstrip("/")

BASE = os.path.join(KDIR, "fs/proc/base.c")
SEQ = os.path.join(KDIR, "fs/seq_file.c")
SETLOCALVERSION = os.path.join(KDIR, "scripts/setlocalversion")
HEADER = os.path.join(KDIR, "include/linux/lineage_hide.h")
KCONFIG_SYMBOL = "KSU_SUSFS_LINEAGE_HIDE"
KCONFIG_BLOCK = """config KSU_SUSFS_LINEAGE_HIDE
    bool "Enable hiding LineageOS names in procfs paths"
    depends on KSU_SUSFS
    default y
    help
        Rewrite LineageOS identifiers in procfs path output shown to
        application processes, following SUSFS visibility rules."""


def resolve_kconfig():
    default = os.path.join(KDIR, "KernelSU/kernel/Kconfig")
    if os.path.isfile(default):
        return default

    link = os.path.join(KDIR, "drivers/kernelsu")
    if os.path.exists(link):
        candidate = os.path.join(
            os.path.dirname(os.path.realpath(link)), "kernel", "Kconfig"
        )
        if os.path.isfile(candidate):
            return candidate
    return default


KCONFIG = resolve_kconfig()

HEADER_TEXT = """/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Scrub LineageOS identifiers out of path strings that procfs shows to
 * application processes, following SUSFS visibility rules.  Only the display
 * string is rewritten in place; file access is not affected.
 */
#ifndef _LINUX_LINEAGE_HIDE_H
#define _LINUX_LINEAGE_HIDE_H

#include <linux/types.h>

#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE
#include <linux/cred.h>
#include <linux/kernel.h>
#include <linux/sched.h>
#include <linux/string.h>
#ifdef CONFIG_KSU_SUSFS
#include <linux/susfs_def.h>
#endif
#if defined(CONFIG_KSU_SUSFS) && defined(CONFIG_KSU_SUSFS_SUS_PATH)
extern bool susfs_is_uid_allowed_for_sus_path(uid_t uid);
#endif

#define LINEAGE_HIDE_APP_UID_MIN 10000
#endif /* CONFIG_KSU_SUSFS_LINEAGE_HIDE */

static inline bool lineage_hide_active(void)
{
#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE
#ifdef CONFIG_KSU_SUSFS
\tif (!susfs_is_current_proc_umounted_app())
\t\treturn false;
#ifdef CONFIG_KSU_SUSFS_SUS_PATH
\tif (susfs_is_uid_allowed_for_sus_path(current_uid().val % 100000))
\t\treturn false;
#endif
\treturn true;
#else
\treturn current_uid().val >= LINEAGE_HIDE_APP_UID_MIN;
#endif
#else
\treturn false;
#endif
}

static inline void lineage_hide_scrub_rom_names(char *path)
{
#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE
\tchar *p;

\tif (!path || !lineage_hide_active())
\t\treturn;

\tfor (p = path; *p; p++) {
\t\tif (!strncasecmp(p, "lineage", 7)) {
\t\t\tmemcpy(p, "_______", 7);
\t\t\tp += 6;
\t\t}
\t}
#else
\t(void)path;
#endif
}

#endif /* _LINUX_LINEAGE_HIDE_H */
"""

BASE_INCLUDE = "#include <linux/lineage_hide.h>"
BASE_CALL = "lineage_hide_scrub_rom_names(pathname);"
BASE_INCLUDE_BLOCK = (
    "#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE\n"
    "#include <linux/lineage_hide.h>\n"
    "#endif"
)
BASE_CALL_BLOCK = (
    "#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE\n"
    "\t" + BASE_CALL + "\n"
    "#endif"
)
BASE_ANCHOR = "\tlen = tmp + PAGE_SIZE - 1 - pathname;\n"
SEQ_INCLUDE = "#include <linux/lineage_hide.h>"
SEQ_INCLUDE_BLOCK = (
    "#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE\n"
    "#include <linux/lineage_hide.h>\n"
    "#endif"
)
SEQ_SIG = "int seq_file_path(struct seq_file *m, struct file *file, const char *esc)"
SEQ_ORIGINAL = "\treturn seq_path(m, &file->f_path, esc);\n"
SEQ_PATCHED = (
    "#ifdef CONFIG_KSU_SUSFS_LINEAGE_HIDE\n"
    "\tif (lineage_hide_active()) {\n"
    "\t\tchar *buf;\n"
    "\t\tsize_t size = seq_get_buf(m, &buf);\n"
    "\t\tint res = -1;\n"
    "\n"
    "\t\tif (size) {\n"
    "\t\t\tchar *p = d_path(&file->f_path, buf, size);\n"
    "\n"
    "\t\t\tif (!IS_ERR(p)) {\n"
    "\t\t\t\tchar *end;\n"
    "\n"
    "\t\t\t\tlineage_hide_scrub_rom_names(p);\n"
    "\t\t\t\tend = mangle_path(buf, p, esc);\n"
    "\t\t\t\tif (end)\n"
    "\t\t\t\t\tres = end - buf;\n"
    "\t\t\t}\n"
    "\t\t}\n"
    "\t\tseq_commit(m, res);\n"
    "\n"
    "\t\treturn res;\n"
    "\t}\n"
    "#endif\n"
    "\n"
    "\treturn seq_path(m, &file->f_path, esc);\n"
)
SETLOCAL_HG_ORIGINAL = (
    "\t\tcase \"$hgid\" in\n"
    "\t\t\t*+|*+\\ *) printf '%s' -dirty ;;\n"
    "\t\tesac\n"
)
SETLOCAL_HG_PATCHED = (
    "\t\tcase \"$hgid\" in\n"
    "\t\t\t*+|*+\\ *)\n"
    "\t\t\t\tif [ \"$CONFIG_KSU_SUSFS_LINEAGE_HIDE\" != \"y\" ] &&\n"
    "\t\t\t\t   ! grep -qx \"CONFIG_KSU_SUSFS_LINEAGE_HIDE=y\" include/config/auto.conf 2>/dev/null &&\n"
    "\t\t\t\t   ! grep -qx \"CONFIG_KSU_SUSFS_LINEAGE_HIDE=y\" .config 2>/dev/null; then\n"
    "\t\t\t\t\tprintf '%s' -dirty\n"
    "\t\t\t\tfi\n"
    "\t\t\t\t;;\n"
    "\t\tesac\n"
)


# The pipeline that looks for changes and the depth of this line differ between kernels.
def dirty_line(tabs):
    return tabs + "printf '%s' -dirty\n"


def guarded_dirty_line(tabs):
    return (
        tabs + "if [ \"$CONFIG_KSU_SUSFS_LINEAGE_HIDE\" != \"y\" ] &&\n"
        + tabs + "   ! grep -qx \"CONFIG_KSU_SUSFS_LINEAGE_HIDE=y\" include/config/auto.conf 2>/dev/null &&\n"
        + tabs + "   ! grep -qx \"CONFIG_KSU_SUSFS_LINEAGE_HIDE=y\" .config 2>/dev/null; then\n"
        + tabs + "\tprintf '%s' -dirty\n"
        + tabs + "fi\n"
    )


def legacy_dirty_line(tabs):
    return (
        tabs + "if [ \"$CONFIG_KSU_SUSFS_LINEAGE_HIDE\" != \"y\" ]; then\n"
        + tabs + "\tprintf '%s' -dirty\n"
        + tabs + "fi\n"
    )


def replace_git_line(text, old, new):
    """Returns text with new in place of old after the search for changes, or None."""
    for tabs in ("\t", "\t\t", "\t\t\t"):
        match = re.search(r"\} \|[^\n]*; then\n(" + re.escape(old(tabs)) + ")", text)
        if match:
            return text[: match.start(1)] + new(tabs) + text[match.end(1):]
    return None


SETLOCAL_HG_PATCHED_LEGACY = (
    "\t\tcase \"$hgid\" in\n"
    "\t\t\t*+|*+\\ *)\n"
    "\t\t\t\tif [ \"$CONFIG_KSU_SUSFS_LINEAGE_HIDE\" != \"y\" ]; then\n"
    "\t\t\t\t\tprintf '%s' -dirty\n"
    "\t\t\t\tfi\n"
    "\t\t\t\t;;\n"
    "\t\tesac\n"
)


def read(path):
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
        return fh.read()


def backup(path):
    bak = path + ".lineage_hide.bak"
    if os.path.exists(path) and not os.path.exists(bak):
        shutil.copy2(path, bak)


def write(path, text):
    backup(path)
    mode = os.stat(path).st_mode & 0o7777 if os.path.exists(path) else None
    tmp = path + ".lineage_hide.tmp"
    with open(tmp, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write(text)
    if mode is not None:
        os.chmod(tmp, mode)
    os.replace(tmp, path)


def kconfig_entry_bounds(lines, symbol):
    start = None
    for i, line in enumerate(lines):
        if line.rstrip("\r\n").strip() == "config " + symbol:
            start = i
            break
    if start is None:
        return None
    end = start + 1
    while end < len(lines):
        raw = lines[end]
        if raw.strip() and not raw[0].isspace():
            break
        end += 1
    return start, end


def kconfig_entry_text(lines, symbol):
    bounds = kconfig_entry_bounds(lines, symbol)
    if bounds is None:
        return None
    return "".join(lines[bounds[0]:bounds[1]]).strip("\n")


def plan_kconfig_apply(text):
    lines = text.splitlines(keepends=True)
    current = kconfig_entry_text(lines, KCONFIG_SYMBOL)
    expected = KCONFIG_BLOCK.strip("\n")
    if current is not None and current == expected:
        return text, "already applied"
    block_lines = [line + "\n" for line in KCONFIG_BLOCK.splitlines()]
    bounds = kconfig_entry_bounds(lines, KCONFIG_SYMBOL)
    if bounds is not None:
        old = lines[bounds[0]:bounds[1]]
        trailing = []
        while old and not old[-1].strip():
            trailing.insert(0, old.pop())
        lines[bounds[0]:bounds[1]] = block_lines + (trailing or ["\n"])
        return "".join(lines), "patched"
    menu_idx = None
    for i, line in enumerate(lines):
        if line.strip() == 'menu "KernelSU - SUSFS"':
            menu_idx = i
            break
    if menu_idx is None:
        raise RuntimeError('menu "KernelSU - SUSFS" not found in KernelSU/kernel/Kconfig')
    end_idx = None
    for i in range(menu_idx + 1, len(lines)):
        if lines[i].strip() == "endmenu":
            end_idx = i
            break
    if end_idx is None:
        raise RuntimeError('endmenu for "KernelSU - SUSFS" not found')
    insertion = block_lines + ["\n"]
    if end_idx > 0 and lines[end_idx - 1].strip():
        insertion = ["\n"] + insertion
    lines[end_idx:end_idx] = insertion
    return "".join(lines), "patched"


def plan_kconfig_revert(text):
    lines = text.splitlines(keepends=True)
    bounds = kconfig_entry_bounds(lines, KCONFIG_SYMBOL)
    if bounds is None:
        return text, "not applied"
    del lines[bounds[0]:bounds[1]]
    return "".join(lines), "reverted"


def add_include(text, include, anchor=None):
    if include in text:
        return text
    if anchor and text.count(anchor) == 1:
        return text.replace(anchor, anchor + include + "\n", 1)
    match = re.search(r"^#include[^\n]*\n", text, re.M)
    if not match:
        raise RuntimeError("cannot find the include block")
    return text[: match.end()] + include + "\n" + text[match.end():]


def remove_include(text, include):
    return "".join(
        line for line in text.splitlines(keepends=True) if line.strip() != include
    )


def find_function(text, name):
    match = re.search(
        r"^[A-Za-z_][^\n]*\b" + re.escape(name) + r"\s*\([^\n]*\)\n\{", text, re.M
    )
    if not match:
        return None
    index = match.end() - 1
    depth = 0
    while index < len(text):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return match.start(), index + 1
        index += 1
    return None


def find_seq_function(text):
    return re.search(
        r"(" + re.escape(SEQ_SIG) + r"\n\{\n)(.*?)(\n\}\n)", text, re.S
    )


def plan_base_apply(text):
    if BASE_CALL_BLOCK in text and BASE_INCLUDE_BLOCK in text:
        return text, "already applied"
    if BASE_CALL in text or BASE_INCLUDE in text:
        raise RuntimeError(
            "fs/proc/base.c looks partially patched; clean or revert it first"
        )
    text = add_include(text, BASE_INCLUDE_BLOCK, '#include "internal.h"\n')
    if text.count(BASE_ANCHOR) == 1:
        text = text.replace(BASE_ANCHOR, BASE_CALL_BLOCK + "\n" + BASE_ANCHOR, 1)
        return text, "patched"
    span = find_function(text, "do_proc_readlink")
    if not span:
        raise RuntimeError(
            "do_proc_readlink() not found; this kernel layout is not supported"
        )
    start, end = span
    body = text[start:end]
    match = re.search(r"^\tif \(len > buflen\)\n", body, re.M)
    if not match:
        raise RuntimeError("cannot find an insertion point inside do_proc_readlink()")
    position = start + match.start()
    text = text[:position] + BASE_CALL_BLOCK + "\n" + text[position:]
    return text, "patched"


def plan_base_revert(text):
    if BASE_CALL_BLOCK not in text and BASE_INCLUDE_BLOCK not in text:
        return text, "not applied"
    text = text.replace(BASE_CALL_BLOCK + "\n", "", 1)
    text = text.replace(BASE_INCLUDE_BLOCK + "\n", "", 1)
    return text, "reverted"


def plan_seq_apply(text):
    if "lineage_hide_active" in text and SEQ_INCLUDE_BLOCK in text:
        return text, "already applied"
    if "lineage_hide_active" in text or SEQ_INCLUDE in text:
        raise RuntimeError(
            "fs/seq_file.c looks partially patched; clean or revert it first"
        )
    text = add_include(text, SEQ_INCLUDE_BLOCK, "#include <linux/seq_file.h>\n")
    match = find_seq_function(text)
    if not match:
        raise RuntimeError("seq_file_path() not found; this kernel layout is not supported")
    if match.group(2).strip() != "return seq_path(m, &file->f_path, esc);":
        raise RuntimeError("seq_file_path() has an unexpected body; patch it manually")
    text = (
        text[: match.start()]
        + SEQ_SIG
        + "\n{\n"
        + SEQ_PATCHED
        + "}\n"
        + text[match.end():]
    )
    return text, "patched"


def plan_seq_revert(text):
    if "lineage_hide_active" not in text and SEQ_INCLUDE_BLOCK not in text:
        return text, "not applied"
    match = find_seq_function(text)
    if not match:
        raise RuntimeError("seq_file_path() not found while reverting")
    text = (
        text[: match.start()]
        + SEQ_SIG
        + "\n{\n"
        + SEQ_ORIGINAL
        + "}\n"
        + text[match.end():]
    )
    return text.replace(SEQ_INCLUDE_BLOCK + "\n", "", 1), "reverted"


def plan_setlocalversion_apply(text):
    original = text
    if replace_git_line(text, guarded_dirty_line, guarded_dirty_line) is None:
        text = replace_git_line(text, dirty_line, guarded_dirty_line) or replace_git_line(
            text, legacy_dirty_line, guarded_dirty_line
        )
        if text is None:
            raise RuntimeError(
                "scripts/setlocalversion has no dirty-suffix marker; this kernel layout is not supported"
            )
    # Linux 5.15 and later have no part for Mercurial.
    if SETLOCAL_HG_PATCHED not in text:
        text = text.replace(SETLOCAL_HG_PATCHED_LEGACY, SETLOCAL_HG_PATCHED, 1)
        text = text.replace(SETLOCAL_HG_ORIGINAL, SETLOCAL_HG_PATCHED, 1)
    return text, "already applied" if text == original else "patched"


def plan_setlocalversion_revert(text):
    original = text
    text = (
        replace_git_line(text, guarded_dirty_line, dirty_line)
        or replace_git_line(text, legacy_dirty_line, dirty_line)
        or text
    )
    text = text.replace(SETLOCAL_HG_PATCHED, SETLOCAL_HG_ORIGINAL, 1)
    text = text.replace(SETLOCAL_HG_PATCHED_LEGACY, SETLOCAL_HG_ORIGINAL, 1)
    return text, "not applied" if text == original else "reverted"


def header_state():
    if not os.path.exists(HEADER):
        return "missing"
    return "current" if read(HEADER) == HEADER_TEXT else "different"


results = []
try:
    for path in (BASE, SEQ, SETLOCALVERSION, KCONFIG):
        if not os.path.isfile(path):
            raise RuntimeError("%s is missing" % os.path.relpath(path, KDIR))
    base_text = read(BASE)
    seq_text = read(SEQ)
    setlocalversion_text = read(SETLOCALVERSION)
    kconfig_text = read(KCONFIG)

    if MODE == "apply":
        new_base, status_base = plan_base_apply(base_text)
        new_seq, status_seq = plan_seq_apply(seq_text)
        new_setlocalversion, status_setlocalversion = plan_setlocalversion_apply(
            setlocalversion_text
        )
        new_kconfig, status_kconfig = plan_kconfig_apply(kconfig_text)
        status_header = header_state()
        if (
            status_base == "already applied"
            and status_seq == "already applied"
            and status_setlocalversion == "already applied"
            and status_kconfig == "already applied"
            and status_header == "current"
        ):
            print("already applied; nothing to do")
            sys.exit(0)
        if status_base == "patched":
            write(BASE, new_base)
        if status_seq == "patched":
            write(SEQ, new_seq)
        if status_setlocalversion == "patched":
            write(SETLOCALVERSION, new_setlocalversion)
        if status_kconfig == "patched":
            write(KCONFIG, new_kconfig)
        if status_header != "current":
            write(HEADER, HEADER_TEXT)
            status_header = "written"
        results = [
            ("fs/proc/base.c", status_base),
            ("fs/seq_file.c", status_seq),
            ("scripts/setlocalversion", status_setlocalversion),
            ("KernelSU/kernel/Kconfig", status_kconfig),
            ("include/linux/lineage_hide.h", status_header),
        ]
    elif MODE == "revert":
        new_base, status_base = plan_base_revert(base_text)
        new_seq, status_seq = plan_seq_revert(seq_text)
        new_setlocalversion, status_setlocalversion = plan_setlocalversion_revert(
            setlocalversion_text
        )
        new_kconfig, status_kconfig = plan_kconfig_revert(kconfig_text)
        status_header = header_state()
        if (
            status_base == "not applied"
            and status_seq == "not applied"
            and status_setlocalversion == "not applied"
            and status_kconfig == "not applied"
            and status_header == "missing"
        ):
            print("not applied; nothing to do")
            sys.exit(0)
        if status_base == "reverted":
            write(BASE, new_base)
        if status_seq == "reverted":
            write(SEQ, new_seq)
        if status_setlocalversion == "reverted":
            write(SETLOCALVERSION, new_setlocalversion)
        if status_kconfig == "reverted":
            write(KCONFIG, new_kconfig)
        if status_header != "missing":
            os.remove(HEADER)
        results = [
            ("fs/proc/base.c", status_base),
            ("fs/seq_file.c", status_seq),
            ("scripts/setlocalversion", status_setlocalversion),
            ("KernelSU/kernel/Kconfig", status_kconfig),
            ("include/linux/lineage_hide.h", "removed" if status_header != "missing" else "missing"),
        ]
    elif MODE == "check":
        _, status_base = plan_base_apply(base_text)
        _, status_seq = plan_seq_apply(seq_text)
        _, status_setlocalversion = plan_setlocalversion_apply(setlocalversion_text)
        _, status_kconfig = plan_kconfig_apply(kconfig_text)
        status_header = header_state()
        results = [
            ("fs/proc/base.c", status_base),
            ("fs/seq_file.c", status_seq),
            ("scripts/setlocalversion", status_setlocalversion),
            ("KernelSU/kernel/Kconfig", status_kconfig),
            ("include/linux/lineage_hide.h", status_header),
        ]
        print("check %s" % KDIR)
        for name, status in results:
            print("  %-34s %s" % (name, status))
        if (
            status_base == "already applied"
            and status_seq == "already applied"
            and status_setlocalversion == "already applied"
            and status_kconfig == "already applied"
            and status_header == "current"
        ):
            print("result: fully applied")
            sys.exit(0)
        print("result: not fully applied")
        sys.exit(1)
    else:
        raise RuntimeError("unknown mode %s" % MODE)
except RuntimeError as exc:
    print("error: %s" % exc, file=sys.stderr)
    sys.exit(1)

print("%s %s" % (MODE, KDIR))
for name, status in results:
    print("  %-34s %s" % (name, status))
if MODE == "apply":
    print("rebuild the kernel and flash it; the lineage_hide module needs no change")
PY
