#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
#
# selinux_hide_expand.sh - block privileged SELinux context probes from
# application UIDs in KernelSU's selinux_hide feature.
#
# The patch adds guards that make the backup-policy fallback refuse to answer
# for privileged domains, so an app (uid >= 10000) cannot deduce the hidden
# SELinux state through /sys/fs/selinux, /proc/self/attr/current, or the
# App Zygote NETLINK_SELINUX socket security.selinux setxattr path:
#   - my_write_context(): reject blocked privileged contexts
#   - my_write_access():  reject "u:r:shell:s0" + "u:r:su:s0",
#                         "u:r:fsck_untrusted:s0", and blocked contexts
#   - ksu_handle_selinux_setprocattr(): reject blocked contexts
#   - ksu_handle_selinux_inode_setxattr(): reject blocked contexts before
#     context conversion (covers the socket setxattr probe added by
#     DuckDetector commit 51972c08354ef977e0f5423a97ebeafa441be58c)
#
# Blocked contexts: ksu/ksu_file, magisk/magisk_file, lsposed_file,
# droidspacesd, msd_app/msd_daemon, xposed_data/xposed_file, adbroot, su,
# zygisk_file, yukizygisk_file, kp, and every type whose name contains
# "lineage", "livedisplay" or "adbroot", as well as custom_version_prop: an
# App Zygote could otherwise recognize the ROM by its own policy.
#
# The feature is controlled by CONFIG_KSU_SELINUX_HIDE_EXPAND, added under the
# "KernelSU" menu in KernelSU/kernel/Kconfig (depends on KSU, default y).  It
# is a KernelSU selinux_hide feature and does not depend on SUSFS.
#
# It also keeps the KSU commit SHA free of the "-dirty" suffix when the option
# is enabled.
#
# The patcher is semantic (anchors on code, not line numbers) and idempotent,
# so it also works after KernelSU source updates and clang-format changes.
# Edited files are backed up next to the originals as *.selinux_hide.bak.
#
# Usage:
#   selinux_hide_expand.sh [--check|--revert] <tree>
#
# <tree> is either the kernel source root (KernelSU is cloned at
# <tree>/KernelSU and symlinked as drivers/kernelsu) or the KernelSU repo
# root itself.
set -eu

usage() {
    cat <<'EOF'
Usage: selinux_hide_expand.sh [--check|--revert] <tree>

  (no option)  apply the SELinux context guards and Kconfig switch
  --check      report whether the guards are fully in place; no changes
  --revert     remove the guards and Kconfig switch again

<tree> is the kernel source root (contains KernelSU/) or the KernelSU repo
root (contains kernel/Kbuild).

Examples:
  selinux_hide_expand.sh /path/to/kernel
  selinux_hide_expand.sh --check /path/to/kernel/KernelSU
  selinux_hide_expand.sh --revert /path/to/kernel

Rebuild and flash the kernel after applying.  A backup of each edited file is
written next to it as *.selinux_hide.bak.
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
                echo "error: only one tree may be given" >&2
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
if [ ! -d "$KDIR" ]; then
    echo "error: '$KDIR' is not a directory" >&2
    exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
    echo "error: python3 is required to apply the patch" >&2
    exit 1
fi

KDIR=$(cd "$KDIR" && pwd -P)
KSU_ROOT=
# ReSukiSU has selinux_hide_auto.c; KernelSU, KernelSU Next and SukiSU have selinux_hide.c.
is_ksu_root() {
    [ -f "$1/kernel/Kbuild" ] || return 1
    [ -f "$1/kernel/feature/selinux_hide/selinux_hide_auto.c" ] || [ -f "$1/kernel/feature/selinux_hide.c" ]
}
for candidate in "$KDIR" "$KDIR/KernelSU" "$KDIR/KernelSU-Next"; do
    if is_ksu_root "$candidate"; then
        KSU_ROOT=$candidate
        break
    fi
done
if [ -z "$KSU_ROOT" ] && [ -e "$KDIR/drivers/kernelsu" ]; then
    # drivers/kernelsu -> KernelSU/kernel
    candidate=$(dirname "$(realpath "$KDIR/drivers/kernelsu")")
    if is_ksu_root "$candidate"; then
        KSU_ROOT=$candidate
    fi
fi
if [ -z "$KSU_ROOT" ]; then
    echo "error: KernelSU tree not found under '$KDIR'" >&2
    echo "       expected kernel/feature/selinux_hide.c or kernel/feature/selinux_hide/selinux_hide_auto.c" >&2
    exit 1
fi

python3 - "$MODE" "$KSU_ROOT" <<'PY'
import os
import re
import shutil
import sys

MODE = sys.argv[1]
KSU_ROOT = sys.argv[2].rstrip("/")

KBUILD = os.path.join(KSU_ROOT, "kernel/Kbuild")
AUTO_NAME = "kernel/feature/selinux_hide/selinux_hide_auto.c"
if not os.path.isfile(os.path.join(KSU_ROOT, AUTO_NAME)):
    AUTO_NAME = "kernel/feature/selinux_hide.c"
AUTO = os.path.join(KSU_ROOT, AUTO_NAME)
KCONFIG = os.path.join(KSU_ROOT, "kernel/Kconfig")
KCONFIG_SYMBOL = "KSU_SELINUX_HIDE_EXPAND"
KCONFIG_BLOCK = """config KSU_SELINUX_HIDE_EXPAND
    bool "Enable expanded SELinux context hiding"
    depends on KSU
    default y
    help
        Block privileged SELinux context probes from application UIDs in
        KernelSU selinux_hide, rejecting hidden privileged contexts and
        shell/su/fsck_untrusted probes in the backup-policy fallback."""

HELPERS_BLOCK = """#ifdef CONFIG_KSU_SELINUX_HIDE_EXPAND
static const char *const ksu_selinux_hide_blocked_contexts[] = {
    "u:r:ksu:s0",
    "u:object_r:ksu_file:s0",
    "u:r:magisk:s0",
    "u:object_r:magisk_file:s0",
    "u:object_r:lsposed_file:s0",
    "u:r:droidspacesd:s0",
    "u:r:msd_app:s0",
    "u:r:msd_daemon:s0",
    "u:object_r:xposed_data:s0",
    "u:r:adbroot:s0",
    "u:r:su:s0",
    "u:object_r:xposed_file:s0",
    "u:object_r:zygisk_file:s0",
    "u:object_r:yukizygisk_file:s0",
    "u:r:kp:s0",
};

// Types that LineageOS and the ROMs based on it add to the policy, for example
// u:object_r:lineage_hardware_service:s0.  No stock policy contains them.
static const char *const ksu_selinux_hide_rom_types[] = {
    "lineage",
    "livedisplay",
    "adbroot",
    ":custom_version_prop:",
};

static bool ksu_selinux_hide_names_rom(const char *text, size_t size)
{
    size_t i;

    for (i = 0; i < sizeof(ksu_selinux_hide_rom_types) / sizeof(ksu_selinux_hide_rom_types[0]); i++) {
        if (strnstr(text, ksu_selinux_hide_rom_types[i], size))
            return true;
    }
    return false;
}

static bool ksu_selinux_hide_blocked_context(const void *value, size_t size)
{
    const char *context = (const char *)value;
    size_t context_len, i;

    if (!context || !size)
        return false;

    context_len = strnlen(context, size);
    for (i = 0; i < sizeof(ksu_selinux_hide_blocked_contexts) / sizeof(ksu_selinux_hide_blocked_contexts[0]); i++) {
        const char *blocked = ksu_selinux_hide_blocked_contexts[i];
        size_t blocked_len = strlen(blocked);

        if (context_len >= blocked_len && !memcmp(context, blocked, blocked_len) &&
            (context_len == blocked_len || context[blocked_len] == ':'))
            return true;
    }
    return ksu_selinux_hide_names_rom(context, context_len);
}

static bool ksu_selinux_hide_blocked_context_text(const char *text, size_t size)
{
    size_t i;

    if (!text || !size)
        return false;

    for (i = 0; i < sizeof(ksu_selinux_hide_blocked_contexts) / sizeof(ksu_selinux_hide_blocked_contexts[0]); i++) {
        if (strnstr(text, ksu_selinux_hide_blocked_contexts[i], size))
            return true;
    }
    return ksu_selinux_hide_names_rom(text, size);
}
#endif /* CONFIG_KSU_SELINUX_HIDE_EXPAND */
"""

CONTEXT_CALL_BLOCK = """#ifdef CONFIG_KSU_SELINUX_HIDE_EXPAND
    if (ksu_selinux_hide_blocked_context_text(buf, size)) {
        length = -EINVAL;
        goto out;
    }
#endif
"""

ACCESS_CALL_BLOCK = """#ifdef CONFIG_KSU_SELINUX_HIDE_EXPAND
    if ((strnstr(buf, "u:r:shell:s0", size) && strnstr(buf, "u:r:su:s0", size)) ||
        strnstr(buf, "u:r:fsck_untrusted:s0", size) || ksu_selinux_hide_blocked_context_text(buf, size)) {
        length = -EINVAL;
        goto out;
    }
#endif
"""

SETPROC_CALL_BLOCK = """#ifdef CONFIG_KSU_SELINUX_HIDE_EXPAND
        // Reject hidden privileged contexts only after the same backup-policy
        // parse an invalid context takes, so rejection timing stays symmetric.
        if (ksu_selinux_hide_blocked_context(str, size)) {
            return -EINVAL;
        }
#endif
"""

INODE_CALL_BLOCK = """#ifdef CONFIG_KSU_SELINUX_HIDE_EXPAND
    // App Zygote NETLINK_SELINUX socket context probes reach this hook via
    // setxattr("/proc/self/fd/<fd>", "security.selinux", ...). Hide privileged
    // contexts as nonexistent before validating against the backup policy,
    // otherwise contexts present in the original ROM policy (e.g. adbroot)
    // still yield EACCES and disclose their existence.
    if (ksu_selinux_hide_blocked_context(value, size))
        return -EINVAL;
#endif
"""

HELPER_ANCHOR = "static ssize_t my_write_context(struct file *file, char *buf, size_t size)\n{"

CONTEXT_ANCHORS = (
    "    length = security_sid_to_context_with_policy(backup_sepolicy, sid, &canon, &len);",
    "    length = ksu_security_sid_to_context(backup_policydb, backup_sidtab, sid, &canon, &len);",
)

# What comes before the guard in my_setprocattr() of the different variants.
SETPROC_PREFIXES = (
    "        error = security_context_to_sid_live(value, size, &sid);\n"
    "        if (error) {\n"
    "            return error;\n"
    "        }\n",
    "            if (error2 || error)\n"
    "                return error2 ?: error;\n"
    "        } else if (error) {\n"
    "            return error;\n"
    "        }\n",
)


def read(path):
    with open(path, "r", encoding="utf-8", errors="surrogateescape") as fh:
        return fh.read()


def backup(path):
    bak = path + ".selinux_hide.bak"
    if os.path.exists(path) and not os.path.exists(bak):
        shutil.copy2(path, bak)


def write(path, text):
    backup(path)
    mode = os.stat(path).st_mode & 0o7777 if os.path.exists(path) else None
    tmp = path + ".selinux_hide.tmp"
    with open(tmp, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write(text)
    if mode is not None:
        os.chmod(tmp, mode)
    os.replace(tmp, path)


def plan_kbuild_apply(text):
    lines = text.splitlines(keepends=True)
    dirty_idx = None
    dirty_re = re.compile(r"^[ \t]*KSU_COMMIT_SHA[ \t]*:=[ \t]*\$\(KSU_COMMIT_SHA\)-dirty[ \t]*$")
    for i, line in enumerate(lines):
        if dirty_re.match(line.rstrip("\r\n")):
            dirty_idx = i
            break
    if dirty_idx is None:
        # Only some variants add "-dirty" to their version.
        if "-dirty" not in text or "ifndef CONFIG_KSU_SELINUX_HIDE_EXPAND" in text:
            return text, "already applied"
        raise RuntimeError("cannot find KSU_COMMIT_SHA dirty block in kernel/Kbuild")
    if dirty_idx > 0 and lines[dirty_idx - 1].strip() == "ifndef CONFIG_KSU_SELINUX_HIDE_EXPAND":
        return text, "already applied"
    if dirty_idx == 0 or not lines[dirty_idx - 1].lstrip().startswith("ifneq "):
        raise RuntimeError("unexpected Kbuild layout around KSU_COMMIT_SHA dirty block")
    if dirty_idx + 1 >= len(lines) or lines[dirty_idx + 1].strip() != "endif":
        raise RuntimeError("unexpected Kbuild layout around KSU_COMMIT_SHA dirty block")
    lines.insert(dirty_idx, "ifndef CONFIG_KSU_SELINUX_HIDE_EXPAND\n")
    lines.insert(dirty_idx + 3, "endif\n")
    return "".join(lines), "patched"


def plan_kbuild_revert(text):
    lines = text.splitlines(keepends=True)
    dirty_re = re.compile(r"^[ \t]*KSU_COMMIT_SHA[ \t]*:=[ \t]*\$\(KSU_COMMIT_SHA\)-dirty[ \t]*$")
    for i, line in enumerate(lines):
        if line.strip() != "ifndef CONFIG_KSU_SELINUX_HIDE_EXPAND":
            continue
        if (i + 3 < len(lines) and dirty_re.match(lines[i + 1].rstrip("\r\n")) and
                lines[i + 2].strip() == "endif" and lines[i + 3].strip() == "endif"):
            del lines[i + 3]
            del lines[i]
            return "".join(lines), "reverted"
        raise RuntimeError("Kbuild has an unexpected CONFIG_KSU_SELINUX_HIDE_EXPAND block")
    return text, "not applied"


def replace_old_helpers(text):
    """Brings the helpers that an earlier version of this script added up to date."""
    if HELPERS_BLOCK in text:
        return text
    return re.sub(
        r"#ifdef CONFIG_KSU_SELINUX_HIDE_EXPAND\nstatic const char \*const ksu_selinux_hide_blocked_contexts"
        r".*?#endif /\* CONFIG_KSU_SELINUX_HIDE_EXPAND \*/\n",
        lambda match: HELPERS_BLOCK,
        text,
        count=1,
        flags=re.DOTALL,
    )


def plan_auto_apply(text):
    changed = False
    if "CONFIG_KSU_SUSFS_SELINUX_HIDE_EXPAND" in text:
        text = text.replace("CONFIG_KSU_SUSFS_SELINUX_HIDE_EXPAND", "CONFIG_KSU_SELINUX_HIDE_EXPAND")
        changed = True

    updated = replace_old_helpers(text)
    changed = changed or updated != text
    text = updated

    if HELPERS_BLOCK not in text:
        if text.count(HELPER_ANCHOR) != 1:
            raise RuntimeError("cannot find my_write_context insertion point in " + AUTO_NAME)
        text = text.replace(HELPER_ANCHOR, HELPERS_BLOCK + "\n" + HELPER_ANCHOR, 1)
        changed = True

    # The second one is for kernels before 5.10, which not every variant supports.
    context_anchors = [anchor for anchor in CONTEXT_ANCHORS if anchor in text]
    context_count = text.count(CONTEXT_CALL_BLOCK)
    if context_count == 0:
        if CONTEXT_ANCHORS[0] not in context_anchors:
            raise RuntimeError("cannot find my_write_context guard insertion point")
        for anchor in context_anchors:
            if text.count(anchor) != 1:
                raise RuntimeError("cannot find my_write_context guard insertion point")
            text = text.replace(anchor, CONTEXT_CALL_BLOCK + "\n" + anchor, 1)
        changed = True
    elif context_count != len(context_anchors):
        raise RuntimeError(AUTO_NAME + " looks partially patched (write_context guards)")

    if ACCESS_CALL_BLOCK not in text:
        access_anchor = (
            "    length = ksu_avc_has_perm_compat(current_sid(), SECINITSID_SECURITY, "
            "SECCLASS_SECURITY, SECURITY__COMPUTE_AV, NULL);"
        )
        if text.count(access_anchor) != 1:
            raise RuntimeError("cannot find my_write_access guard insertion point")
        text = text.replace(access_anchor, ACCESS_CALL_BLOCK + "\n" + access_anchor, 1)
        changed = True

    if SETPROC_CALL_BLOCK not in text:
        found = [prefix for prefix in SETPROC_PREFIXES if text.count(prefix + "    }\n") == 1]
        if len(found) != 1:
            raise RuntimeError("cannot find setprocattr guard insertion point")
        text = text.replace(found[0] + "    }\n", found[0] + SETPROC_CALL_BLOCK + "    }\n", 1)
        changed = True

    inode_anchor = "    sbsec = ksu_selinux_superblock(inode->i_sb);"
    if INODE_CALL_BLOCK not in text:
        if text.count(inode_anchor) != 1:
            raise RuntimeError("cannot find inode_setxattr guard insertion point")
        text = text.replace(inode_anchor, INODE_CALL_BLOCK + "\n" + inode_anchor, 1)
        changed = True

    return text, "patched" if changed else "already applied"


def plan_auto_revert(text):
    changed = False
    if "CONFIG_KSU_SUSFS_SELINUX_HIDE_EXPAND" in text:
        text = text.replace("CONFIG_KSU_SUSFS_SELINUX_HIDE_EXPAND", "CONFIG_KSU_SELINUX_HIDE_EXPAND")
    text = replace_old_helpers(text)
    if HELPERS_BLOCK + "\n" + HELPER_ANCHOR in text:
        text = text.replace(HELPERS_BLOCK + "\n" + HELPER_ANCHOR, HELPER_ANCHOR, 1)
        changed = True
    if CONTEXT_CALL_BLOCK in text:
        text = text.replace(CONTEXT_CALL_BLOCK + "\n", "")
        changed = True
    if ACCESS_CALL_BLOCK in text:
        text = text.replace(ACCESS_CALL_BLOCK + "\n", "", 1)
        changed = True
    if SETPROC_CALL_BLOCK in text:
        text = text.replace(SETPROC_CALL_BLOCK, "", 1)
        changed = True
    if INODE_CALL_BLOCK in text:
        text = text.replace(INODE_CALL_BLOCK + "\n", "", 1)
        changed = True
    return text, "reverted" if changed else "not applied"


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
        if line.strip() == 'menu "KernelSU"':
            menu_idx = i
            break
    if menu_idx is None:
        raise RuntimeError('menu "KernelSU" not found in kernel/Kconfig')
    # Before the choice between the hooks, or at the end if there is none.
    insert_idx = None
    for i in range(menu_idx + 1, len(lines)):
        if lines[i].strip() in ("choice", "endmenu"):
            insert_idx = i
            break
    if insert_idx is None:
        raise RuntimeError('end of the KernelSU menu not found')
    insertion = block_lines + ["\n"]
    if insert_idx > 0 and lines[insert_idx - 1].strip():
        insertion = ["\n"] + insertion
    lines[insert_idx:insert_idx] = insertion
    return "".join(lines), "patched"


def plan_kconfig_revert(text):
    lines = text.splitlines(keepends=True)
    bounds = kconfig_entry_bounds(lines, KCONFIG_SYMBOL)
    if bounds is None:
        return text, "not applied"
    del lines[bounds[0]:bounds[1]]
    return "".join(lines), "reverted"


results = []
try:
    for path in (KBUILD, AUTO, KCONFIG):
        if not os.path.isfile(path):
            raise RuntimeError("%s is missing" % os.path.relpath(path, KSU_ROOT))
    kbuild_text = read(KBUILD)
    auto_text = read(AUTO)
    kconfig_text = read(KCONFIG)

    if MODE == "apply":
        new_kbuild, status_kbuild = plan_kbuild_apply(kbuild_text)
        new_auto, status_auto = plan_auto_apply(auto_text)
        new_kconfig, status_kconfig = plan_kconfig_apply(kconfig_text)
        if (
            status_kbuild == "already applied"
            and status_auto == "already applied"
            and status_kconfig == "already applied"
        ):
            print("already applied; nothing to do")
            sys.exit(0)
        if status_kbuild == "patched":
            write(KBUILD, new_kbuild)
        if status_auto == "patched":
            write(AUTO, new_auto)
        if status_kconfig == "patched":
            write(KCONFIG, new_kconfig)
        results = [
            ("kernel/Kbuild", status_kbuild),
            (AUTO_NAME, status_auto),
            ("kernel/Kconfig", status_kconfig),
        ]
    elif MODE == "revert":
        new_kbuild, status_kbuild = plan_kbuild_revert(kbuild_text)
        new_auto, status_auto = plan_auto_revert(auto_text)
        new_kconfig, status_kconfig = plan_kconfig_revert(kconfig_text)
        if (
            status_kbuild == "not applied"
            and status_auto == "not applied"
            and status_kconfig == "not applied"
        ):
            print("not applied; nothing to do")
            sys.exit(0)
        if status_kbuild == "reverted":
            write(KBUILD, new_kbuild)
        if status_auto == "reverted":
            write(AUTO, new_auto)
        if status_kconfig == "reverted":
            write(KCONFIG, new_kconfig)
        results = [
            ("kernel/Kbuild", status_kbuild),
            (AUTO_NAME, status_auto),
            ("kernel/Kconfig", status_kconfig),
        ]
    elif MODE == "check":
        _, status_kbuild = plan_kbuild_apply(kbuild_text)
        _, status_auto = plan_auto_apply(auto_text)
        _, status_kconfig = plan_kconfig_apply(kconfig_text)
        results = [
            ("kernel/Kbuild", status_kbuild),
            (AUTO_NAME, status_auto),
            ("kernel/Kconfig", status_kconfig),
        ]
        print("check %s" % KSU_ROOT)
        for name, status in results:
            print("  %-46s %s" % (name, status))
        if (
            status_kbuild == "already applied"
            and status_auto == "already applied"
            and status_kconfig == "already applied"
        ):
            print("check: guards are fully applied in %s" % KSU_ROOT)
            sys.exit(0)
        print("check: guards are not fully applied in %s" % KSU_ROOT)
        sys.exit(1)
    else:
        raise RuntimeError("unknown mode %s" % MODE)
except RuntimeError as exc:
    print("error: %s" % exc, file=sys.stderr)
    sys.exit(1)

if MODE == "apply":
    print("apply %s" % KSU_ROOT)
elif MODE == "revert":
    print("revert %s" % KSU_ROOT)
for name, status in results:
    print("  %-46s %s" % (name, status))
if MODE == "apply":
    print("applied; rebuild the kernel and flash it")
else:
    print("reverted; rebuild the kernel and flash it")
PY
