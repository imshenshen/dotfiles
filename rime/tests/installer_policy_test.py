"""Validate the real distribution metadata, before or after PKG expansion."""
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]/'distribution/Distribution'
root = ET.parse(path).getroot()
assert root.tag == 'installer-gui-script'
for element in root.iter():
    assert element.get('onConclusion') not in ('RequireLogout','RequireRestart','RecommendRestart'), element.attrib
    assert element.get('postinstall-action') not in ('logout','restart'), element.attrib
refs = [e for e in root.findall('pkg-ref') if e.text and e.text.strip()]
assert len(refs) == 1 and refs[0].get('id') == 'im.rime.inputmethod.Squirrel'
# productbuild rewrites an embedded component URL to a XAR fragment.
assert refs[0].text.strip() in ('Squirrel-component.pkg', '#Squirrel-component.pkg')
print('PASS: installer requires neither logout nor restart')

# Prevent recurrence of the confirmed unsafe install/build side effects.
project = Path(__file__).resolve().parents[1]
postinstall = (project/'distribution/scripts/postinstall').read_text()
assert 'defaults write com.apple.HIToolbox' not in postinstall
assert '--select-input-source' not in postinstall
assert '--repair-input-source' not in postinstall
assert 'lsregister' not in postinstall and 'killall' not in postinstall and '--quit' not in postinstall
assert postinstall.index('pkgutil --pkg-info') < postinstall.index('--register-input-source')
assert 'exit 0' in postinstall[postinstall.index('pkgutil --pkg-info'):postinstall.index('--register-input-source')]
assert 'Contents/Helpers/SourceRecovery" --prepare' in postinstall
package_script = (project/'tools/package_squirrel.sh').read_text()
assert 'SourceRecovery' in package_script
assert 'InstallerPreservesEnabledInputSources -bool true' in package_script
assert 'InputSourceCleanup' not in package_script
recovery = (project/'native/installer/SourceRecovery.swift').read_text()
assert 'disableParent' not in recovery
assert 'TISDisableInputSource(parent)' not in recovery
assert 'restorableSource' in recovery
assert 'CFPreferencesSetAppValue("AppleEnabledInputSources"' not in recovery
assert 'if refreshLayout != nil { stopRunningServers() }' in recovery
assert 'if selected, let refreshLayout { selected = cycleSelection(through: refreshLayout.id) }' in recovery
preinstall = (project/'distribution/scripts/preinstall').read_text()
local_install = (project/'tools/install_squirrel.sh').read_text()
for script in (preinstall, postinstall, local_install):
    assert all(command not in script for command in ('--quit', 'killall', 'InputSourceCleanup'))
assert 'current-source.txt' in preinstall
assert 'AppleSelectedInputSources.${index}.Input Mode' in preinstall
assert 'AppleSelectedInputSources.${index}.Bundle ID' in preinstall
assert 'im.rime.inputmethod.Squirrel|' in preinstall
assert 'for index in 0 1 2 3 4 5 6 7 8 9' in preinstall
frontend = project/'.build/squirrel/Sources/SquirrelApplicationDelegate.swift'
if frontend.exists(): assert 'retireLegacyDuplicate' not in frontend.read_text()
build_script = (project/'tools/build_squirrel.sh').read_text()
assert 'single-ascii-input-source.patch' in build_script
assert build_script.index('git apply --reverse --check "${ascii_patch}"') < \
       build_script.index('git apply --reverse --check "${slash_patch}"')
assert build_script.index('git apply "${slash_patch}"') < build_script.index('git apply "${ascii_patch}"')
assert 'ParentSourceRecoveryVersion -integer 4' in package_script
assert 'open "${installed_app}"' not in local_install
for file in ('tools/build_squirrel.sh', 'tools/prepare_release_data.sh'):
    script = (project/file).read_text()
    assert '../MacOS/Squirrel --build' not in script
    assert '../MacOS/rime_deployer --build' in script
print('PASS: installer preserves native switching/consent, and packaging uses a headless deployer')
