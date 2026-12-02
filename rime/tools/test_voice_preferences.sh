#!/usr/bin/env bash
# Offline regressions only: no microphone, cloud account, system permissions, or user defaults edits.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${root}/rime/.build/voice"
mkdir -p "${out}"
src="${root}/rime/native/voice"
flags=(-parse-as-library -module-cache-path "${root}/rime/.build/swift-module-cache")
xcrun swiftc "${flags[@]}" "${src}/VoiceShortcuts.swift" "${root}/rime/tests/voice_shortcuts_test.swift" -o "${out}/voice-shortcuts-test"
"${out}/voice-shortcuts-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${src}/VoiceTranscript.swift" "${root}/rime/tests/voice_text_formatter_test.swift" -o "${out}/voice-text-formatter-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${root}/rime/tests/direct_text_spacing_test.swift" -o "${out}/direct-text-spacing-test"
"${out}/direct-text-spacing-test"
"${out}/voice-text-formatter-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${src}/VoiceDictionary.swift" "${src}/DoubaoDictionary.swift" "${src}/DoubaoDictionaryViews.swift" "${src}/DoubaoDictionaryPush.swift" "${root}/rime/tests/voice_dictionary_test.swift" -o "${out}/voice-dictionary-test"
"${out}/voice-dictionary-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${src}/DoubaoDictionaryPush.swift" "${root}/rime/tests/doubao_push_test.swift" -o "${out}/doubao-push-test"
"${out}/doubao-push-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${src}/DoubaoDictionary.swift" "${root}/rime/tests/doubao_dictionary_test.swift" -o "${out}/doubao-dictionary-test"
"${out}/doubao-dictionary-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${src}/VoiceDictionary.swift" "${src}/DoubaoDictionary.swift" "${src}/DoubaoDictionaryViews.swift" "${src}/DoubaoDictionaryPush.swift" "${root}/rime/tests/terminal_keyboard_spacing_test.swift" -o "${out}/terminal-keyboard-spacing-test"
"${out}/terminal-keyboard-spacing-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceEditing.swift" "${src}/VoiceTranscript.swift" "${root}/rime/tests/voice_manual_resume_test.swift" -o "${out}/voice-manual-resume-test"
"${out}/voice-manual-resume-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceEditing.swift" "${root}/rime/tests/voice_native_range_test.swift" -o "${out}/voice-native-range-test"
"${out}/voice-native-range-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceClipboard.swift" "${root}/rime/tests/voice_clipboard_test.swift" -o "${out}/voice-clipboard-test"
"${out}/voice-clipboard-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceDevices.swift" "${root}/rime/tests/voice_release_defaults_test.swift" -o "${out}/voice-release-defaults-test"
"${out}/voice-release-defaults-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceDevices.swift" "${root}/rime/tests/voice_audio_configuration_test.swift" -o "${out}/voice-audio-configuration-test"
"${out}/voice-audio-configuration-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceClipboard.swift" "${root}/rime/tests/voice_field_editing_test.swift" -o "${out}/voice-field-editing-test"
"${out}/voice-field-editing-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceDevices.swift" "${src}/VoiceBluetoothCapture.swift" "${root}/rime/tests/voice_bluetooth_capture_test.swift" -o "${out}/voice-bluetooth-capture-test"
"${out}/voice-bluetooth-capture-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceEditing.swift" "${root}/rime/tests/voice_web_confirmation_test.swift" -o "${out}/voice-web-confirmation-test"
"${out}/voice-web-confirmation-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceHUDPlacement.swift" "${root}/rime/tests/voice_hud_placement_test.swift" -o "${out}/voice-hud-placement-test"
"${out}/voice-hud-placement-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceHistory.swift" "${root}/rime/tests/voice_history_test.swift" -o "${out}/voice-history-test"
"${out}/voice-history-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceEditing.swift" "${src}/VoiceTranscript.swift" "${root}/rime/tests/voice_inline_delivery_test.swift" -o "${out}/voice-inline-delivery-test"
"${out}/voice-inline-delivery-test"
xcrun swiftc "${flags[@]}" "${src}/VoiceTextFormatter.swift" "${src}/RimeSync.swift" \
  "${src}/RimeDictionarySync.swift" "${src}/RimeSyncService.swift" "${src}/CloudHistoryStore.swift" \
  "${root}/rime/tests/cloud_history_test.swift" -o "${out}/cloud-history-test"
"${out}/cloud-history-test"

bash "${root}/rime/tools/test_cloud_core.sh"

python3 -m unittest discover -s "${root}/rime/tests" -p 'test_doubao_sync_state.py'

bash "${root}/rime/tools/test_slash_palette.sh"

bash "${root}/rime/tools/test_rime_sync.sh"

bash "${root}/rime/tools/test_source_recovery.sh"
bash "${root}/rime/tools/test_input_source_cleanup.sh"
