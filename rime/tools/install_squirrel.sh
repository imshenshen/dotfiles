#!/usr/bin/env bash
# Install the package produced by build_squirrel.sh, keeping a local rollback copy.
set -euo pipefail

dotfiles_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source_dir="${dotfiles_root}/rime/.build/squirrel"
package_path="${source_dir}/package/Squirrel.pkg"
source_app="${source_dir}/build/Build/Products/Release/Squirrel.app"
installed_app='/Library/Input Methods/Squirrel.app'
# Must run as the logged-in user so HOME points at the user data to back up.
if [[ "${EUID}" -eq 0 ]]; then
    echo 'Do not run this script with sudo. Run it as your login user:' >&2
    echo '  sudo -v && SQUIRREL_TERMINAL_AUTH=1 bash rime/tools/install_squirrel.sh' >&2
    exit 1
fi
[[ -f "${package_path}" && -f "${source_app}/Contents/Resources/LocalBuild.plist" ]] || {
    echo 'Run build_squirrel.sh before installing' >&2
    exit 1
}
codesign --verify --deep --strict "${source_app}"
printf 'Package version: %s\n' "$(plutil -extract ReleaseVersion raw "${source_app}/Contents/Resources/LocalBuild.plist")"
backup_root="${dotfiles_root}/rime/.build/backups"
mkdir -p "${backup_root}"
backup_dir="$(mktemp -d "${backup_root}/$(date '+%Y%m%d-%H%M%S').XXXXXX")"
if [[ -d "${installed_app}" ]]; then
    ditto "${installed_app}" "${backup_dir}/Squirrel.app"
fi
# Leave the active input source available during backup and authentication.
if [[ -d "${HOME}/Library/Rime" ]]; then
    ditto "${HOME}/Library/Rime" "${backup_dir}/Rime"
    # Freeze linked dotfiles too: preserving a symlink alone is not a config backup.
    while IFS= read -r -d '' linked_file; do
        if [[ -f "${linked_file}" ]]; then
            ditto "${linked_file}" "${linked_file}.snapshot"
            mv "${linked_file}.snapshot" "${linked_file}"
        fi
    done < <(find "${backup_dir}/Rime" -type l -print0)
fi
printf '%s\n' "${backup_dir}" > "${backup_root}/latest.txt"
if [[ ! -f "${backup_root}/original.txt" ]]; then
    printf '%s\n' "${backup_dir}" > "${backup_root}/original.txt"
fi
printf 'Backup: %s\n' "${backup_dir}"
# macOS normally handles the password in its own authentication dialog.
# SQUIRREL_TERMINAL_AUTH=1 selects the terminal TTY instead: useful when the
# GUI dialog cannot receive the password because of secure-input/IME trouble.
installer_status=0
if [[ "${SQUIRREL_TERMINAL_AUTH:-0}" == 1 ]]; then
    /usr/bin/sudo /usr/sbin/installer -pkg "${package_path}" -target / || installer_status=$?
else
    osascript - "${package_path}" <<'APPLESCRIPT' || installer_status=$?
on run argv
    set packagePath to item 1 of argv
    do shell script "/usr/sbin/installer -pkg " & quoted form of packagePath & " -target /" with administrator privileges
end run
APPLESCRIPT
fi
if (( installer_status != 0 )); then
    echo "Administrator authorization failed (status ${installer_status})." >&2
    echo 'To retry with terminal authentication, run:' >&2
    printf '  sudo installer -pkg %q -target /\n' "${package_path}" >&2
    printf '  SQUIRREL_TERMINAL_AUTH=1 bash %q\n' "${BASH_SOURCE[0]}" >&2
    exit 1
fi
codesign --verify --deep --strict "${installed_app}"
cmp "${source_app}/Contents/MacOS/Squirrel" "${installed_app}/Contents/MacOS/Squirrel"
for component in Contents/Helpers/SourceRecovery Contents/Frameworks/libRimeVoiceBridge.dylib Contents/Helpers/RimeVoice.app/Contents/MacOS/RimeVoice; do
    cmp "${source_app}/${component}" "${installed_app}/${component}"
done
if [[ -f "${source_app}/Contents/Frameworks/rime-plugins/librime-cloud-pinyin.dylib" ]]; then
    cmp "${source_app}/Contents/Frameworks/rime-plugins/librime-cloud-pinyin.dylib" \
        "${installed_app}/Contents/Frameworks/rime-plugins/librime-cloud-pinyin.dylib"
fi
printf 'Installed source commit: '
plutil -extract UpstreamCommit raw "${installed_app}/Contents/Resources/LocalBuild.plist"
printf 'Package files verified. Input-source menu and actual typing still require desktop acceptance.\n'
