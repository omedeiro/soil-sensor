"""PlatformIO pre-build script: stamp the firmware with the commit it was built from.

Defines FIRMWARE_BUILD (see src/config.h) as the short git commit, with a
"-dirty" suffix when tracked files have uncommitted changes. The firmware
reports it in every heartbeat as fw_version, e.g. "2.5.0+1a2b3c4".

Falls back to "nogit" when git is unavailable (a source tarball, say) so the
build never fails because of this script.
"""

import subprocess

Import("env")  # noqa: F821 - provided by PlatformIO/SCons
build_env = env  # noqa: F821


def _git(*args):
    output = subprocess.check_output(
        ("git", *args),
        cwd=build_env.subst("$PROJECT_DIR"),
        stderr=subprocess.DEVNULL,
    )
    return output.decode().strip()


def _build_id():
    try:
        commit = _git("rev-parse", "--short=7", "HEAD")
        dirty = _git("status", "--porcelain", "--untracked-files=no")
    except (OSError, subprocess.CalledProcessError):
        return "nogit"
    return commit + ("-dirty" if dirty else "")


build_id = _build_id()
build_env.Append(CPPDEFINES=[("FIRMWARE_BUILD", build_env.StringifyMacro(build_id))])
print(f"Firmware build id: {build_id}")
