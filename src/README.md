# Keymote

Keymote is a macOS menu-bar app that maps Apple Siri Remote (A2854) and Xiaomi MIRC
(VID/PID `2717:32B8`) to keyboard and system actions.

[界面设计规范与组件预览](DESIGN.md)

## Features

- Configurable tap and long-press actions for the directional clickpad, Back,
  TV, Play/Pause, Mute, volume, and Siri buttons.
- Interactive Apple and MIRC layouts for selecting and editing buttons.
- Independent mappings per remote model, with app-specific inheritance within
  each model. Existing Apple mappings are migrated without replacing user choices.
- App-specific profiles for Terminal, Ghostty, Otty, Rex, Kitty, Chrome, Edge, and
  ChatGPT, plus a default profile. Profiles can inherit an action from the
  default profile.
- Create named profiles with the **+** button beneath the profile list. Choose
  an existing profile to copy its effective mappings for every remote model;
  the copy is independent of future source changes. Optionally link an app for
  automatic switching, or link one later from the profile header. A custom app
  profile takes priority over its built-in profile.
- Delete the selected profile with **−** after confirmation. Default cannot be
  deleted. Deleted profiles stay removed after restarting; deleting a custom
  app profile restores its built-in profile, or Default when none is available.
- Volume buttons switch tabs in supported profiles; long-press continues to
  adjust system volume. The default profile keeps normal system-volume control.
- TV can open a user-selected application. Long-press TV opens the macOS
  application switcher; use Left/Right to select, Centre to confirm, or Back
  to cancel.
- Chinese and English interfaces, light/dark/system appearance options, and a
  Dock visibility setting.
- Local voice recognition on Apple Silicon or cloud transcription with OpenAI or OpenRouter.
  Provider credentials are encrypted in local configuration.

Under **Settings → General → Language**, Follow System uses the first supported macOS
language (Simplified Chinese for Chinese, otherwise English with English as
the fallback). Existing language selections are preserved. Changing the UI
language leaves speech recognition and translation preferences unchanged.

## Smart voice input

Enable smart voice input in **Voice**. Allow microphone, input monitoring and accessibility access. The keyboard works without a paired remote.

- **Models → Speech recognition** offers Qwen3-ASR 0.6B Q5_K (594 MB), SenseVoice Small INT8 (240 MB) and TinyASR Chinese (39 MB). Choose Download, or import the matching GGUF file or a folder containing the exact files shown by Import. Installation verifies SHA-256 before replacing an existing model. The model folder is under Application Support/Keymote/Models/ASR.
- Use **Test** or **Compare** to record once, import audio or synthesize an example on this Mac. Tests bypass history, AI polishing and cursor insertion. Only **Use** or **Use by default** changes the active model.
- Qwen uses Metal by default and retries locally on CPU if the GPU fails. SenseVoice and TinyASR use CPU. TinyASR uses simplified Chinese even in automatic mode. GPU acceleration, preloading and TinyASR beam width are in Voice. Idle models unload after 30 minutes or on memory pressure.
- Local recognition never falls back to cloud transcription. For offline dictation, select local polishing or disable polishing. Without a configured text service, local dictation returns the raw transcript. Translation and editing use the separate text service.
- **Models → Text processing** downloads [Qwen3 8B](https://huggingface.co/Qwen/Qwen3-8B-GGUF) (5.03 GB), [Qwen3 14B](https://huggingface.co/Qwen/Qwen3-14B-GGUF) (9.00 GB) or [Gemma 4 E2B](https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF) (3.11 GB) from pinned Hugging Face revisions. All use Q4_K_M GGUF. Resume a partial download after restarting, or import the matching file. Compare uses synthetic examples, pasted text or saved transcripts. Select cloud providers explicitly and confirm before sending test text.
- In **Voice**, choose a local or cloud model separately in **Speech recognition**, **Text polishing** and **Assistant settings**. Dictation and the assistant share the recognizer. Each cloud model picker can use the provider default or pin a model for that task. Changing the polishing provider preserves the assistant choice.
- In **Models → Text processing**, choose **Use for polishing** or **Use for assistant** after installation. Local processing requires the Apple Silicon helper. No model weights ship in the app. Failed local polishing lets you retry, copy or insert the transcript without cloud fallback. To keep audio local too, choose local speech recognition.
- **Models → Cloud providers** retains OpenAI and OpenRouter settings. Select Cloud in Voice to send finished recordings to the selected provider.

Model preloading leaves audio hardware idle. Each recording installs a fresh input tap
and buffer. Stopping removes the tap, stops the engine and disables voice processing.
Only a standard engine with a matching, non-Bluetooth input route can be reused.
Each Bluetooth recording creates a fresh engine. The listening indicator waits for the
first microphone buffer, including silence. A stream that starts without delivering
audio within 1.2 seconds goes through the existing device retry process.

**Pause playback while recording** is on by default for voice input and model test recordings.
Keymote pauses the system Now Playing session when macOS permits it, including browser audio
rendered by helper processes. If macOS withholds the player ID, Keymote can still send
explicit Pause and Play commands when a single supported Chromium browser owns every
active audio output. An idle browser can briefly retain an audio stream after pausing,
so this fallback cannot always distinguish a recent manual pause from active playback.
Keymote checks for a different player or output before resuming. Before microphone
preparation it remembers the active output process IDs for up to two seconds. This
allows browser playback to be paused after shortcut confirmation even if Bluetooth
temporarily hides the audio stream. An empty result is checked again after 240 ms,
at input readiness and 400 ms later, only while recording and until an action succeeds.
For other sources Keymote tries explicit player menu actions, then temporary default
output mute. Muted streams continue advancing.
Stopping or cancelling schedules playback to resume after 350 ms so Bluetooth audio can settle. A new recording during that interval keeps playback paused. Noise reduction tests do not
pause media. Turn off playback pausing in audio settings to use optional volume reduction instead.

Pressing Fn prepares the device without starting a recording. For dictation, releasing Fn confirms the shortcut. Once the secure
field and provider checks pass, capture can start while Keymote reads context.
Recording follows the system input by default. You can pin a microphone in
Voice settings. If unavailable at startup, the system input is used instead.
After manual stop, continuous near-silence longer than five seconds is
shortened locally before recognition to one second between phrases or 0.3 seconds
at either end. Pauses of five seconds or less remain intact.

Voice stays off by default. Existing cloud selections are preserved.

Choose **Settings → General → Capsule waveform** to preview and select **Bars**
(the default) or **Line**. The line rests flat in silence and moves with speech.
Previously saved app-specific waveform preferences still apply.

| Operation | Mac | Apple Siri Remote A2854 |
| --- | --- | --- |
| Dictate | Fn | Tap Siri |
| Translate | Fn + Left Shift | Hold Siri, then release |
| Assistant or edit selected text | Fn + Space | Double tap Siri |
| Generate or edit code | Fn + grave accent (`) | — |
| Finish | Fn | Tap Siri |
| Cancel | Esc | Back |
| Choose translation language | Hold Fn and tap Left Shift again, or use arrows | Directional pad |

In **Voice → Translation languages**, choose **Add language** and select a preset.
The recording capsule shows a read-only target language abbreviation. Drag languages in settings to reorder them. Each translation starts with the first language. Keep Fn
held and tap Left Shift again to advance, wrapping back to the first language.
Release Fn to keep recording, then tap Fn alone to finish. Both inputs
control the same recording. If macOS or another app handles Fn, disable its
conflicting shortcut. Some external keyboards handle Fn internally. Custom Siri
bindings take precedence unless you enable the override. Xiaomi continues using
its existing bindings.

In **Cloud providers**, enable the providers you need, enter your own keys, select
models from each provider’s menus and save. Existing saved IDs remain available
even when absent from the presets.

The [OpenAI text presets](https://developers.openai.com/api/docs/models) include
`gpt-6-luna`, `gpt-6.1-terra`, `gpt-6.2-sol` and `gpt-6.3-astra`. To look up
your account's models, save and enable the OpenAI key and click **Refresh models**.
The circular arrow next to the OpenAI speech model in **Voice → Speech recognition**
also refreshes the list used by text polishing and the assistant.
This requests only the [model list](https://developers.openai.com/api/reference/resources/models/methods/list/)
and caches matching names and the refresh time on this Mac. Changing or removing
the key clears that cache. A refresh preserves your selections. **Not listed**
means the last refresh did not return that model for this task. Search appears
when a menu has more than ten choices. Availability of individual tools may vary.

**Test speech** generates a fixed English sentence locally
with macOS and sends that synthetic WAV to the chosen speech service. **Test
text** sends a short fixed prompt. Each check saves the current card and displays
the response there. No microphone or input context is used. For OpenAI, the
suggested recording model is
`gpt-transcribe`. In **Voice**, select recognition and text services independently.
Cloud recognition sends audio and may include dictionary terms. Code input sends the transcript and editable selection to the configured cloud text model. Specify the SQL dialect or programming language in the request. Press Fn to finish. Keymote inserts the code without pressing Return. Cloud polishing,
translation and editing send the transcript, scene, cloud-approved terms and, for
editing, the selected text. With a selection, surrounding text stays local.
Dictate a replacement directly or use Edit to describe the change. If a response
appears to include surrounding text and the replacement cannot be isolated,
Keymote shows it for review without writing. Only the current recording is polished at the cursor. Optional local checks use up to 500 preceding and 300 following UTF-16 units to verify the destination and detect duplication. For ordinary cloud polishing, Keymote automatically shares up to 200 preceding and 80 following UTF-16 units with the configured text provider. Secure fields, terminals, unverified targets and detected sensitive passages are excluded. Turn off AI polishing to insert the raw transcript. Translate and edit always require a configured text model.

AI polishing turns rambling dictation into clear written prose while preserving
questions, constraints and uncertainty. Chat stays conversational, email uses
professional language and developer tools favor compact technical wording.
Explicit tone and verbatim requests take priority. This uses the existing model call.

Smart formatting is under Voice → Text polishing. Automatic follows the
destination, Markdown prefers structured markup, and Plain text uses paragraphs
and simple numbering. A spoken layout cue for supplied text takes priority.
For example, dictate “以下内容整理成有序列表：第一点，写测试；第二点，代码审核。”
to insert a numbered list. A request addressed to a recipient, such as asking
Codex to produce a Markdown report, stays in the prompt. Formatting shares the
existing text-model request. Turning off AI polishing bypasses it for dictation.
Markdown is inserted as text and rendering depends on the receiving app.

When a cloud upload fails, the capsule shows the reason above the controls.
Retry within two minutes using the circular arrow, Return or the remote
center button. Keymote keeps only a temporary in-memory retry copy of the failed
recording until dismissal, timeout or successful recognition. A failed text
request can be retried using the transcript. If insertion cannot be verified,
check the destination before copying the result. No automatic repeat paste is
performed.

In the ChatGPT desktop app, Keymote rechecks the original field and selection,
then sends one Command-V without Return. It waits for the editor to publish the
change and restores the previous clipboard unless another copy replaced it.
If ChatGPT is in the background, Keymote waits for you to return before pasting.

In supported terminal apps including Rex, dictation and translation can paste a
single line into the same focused terminal without pressing Return. Keymote
checks the foreground process, window and available focus information. Terminal
scrollback is excluded. “Paste sent” confirms dispatch, without reading terminal contents.
Terminals may not expose individual panes, cursor movement or password prompts.
Avoid switching panes during processing. Keymote can paste raw multiline Markdown
into a recognized foreground TUI (Codex, Claude, OpenCode, Gemini or Aider).
Rex requires a local session with bracketed paste enabled. Otty, Terminal and
iTerm2 require a matching local foreground process on the selected TTY. macOS
may ask for Automation permission to read the session identifier or TTY.
Keymote checks the same pane and process again before pasting. For a confirmed
local Rex TUI, even single lines use a native paste event addressed to the original
block. Changes to the TUI title and cursor during redraw do not invalidate that
target. The transcript travels over stdin without replacing the clipboard.
Other terminals use Command-V. Neither path sends Return. If the check fails, the program is unknown, or control
characters other than line breaks are present, the result stays available for
review and copying.

If you switch apps, Keymote can write directly to the original accessible field
without activating its window or using the clipboard. This requires the same
window, document, field, selection and surrounding context. Unsupported fields
and terminals wait up to two minutes for the original application to return.
Fn or Siri during this wait opens the result for manual copying and stops
automatic delivery. Esc or Back cancels it. Return to the original app to
retry the destination checks. Even single-line delayed terminal pastes require
the original supported TUI session and process. Changed targets, closed apps,
timeouts and unconfirmed writes fall back to review. With history enabled,
the pending result and final status share one entry in **Voice → History**.

When you start dictation or translation outside an editable field, the result
opens above the Dock. Moving focus later does not redirect the text. Press
Return, tap Siri or click Copy to copy it. Esc, Back or Close dismiss the result
without changing the clipboard. Editing requires an editable selection. Assistant is enabled by default for selection questions and drafting without a selection.

**Voice → Voice history** keeps the latest 100 completed results by default.
The encrypted file is stored in Application Support/Keymote on this Mac using
a dedicated Keychain key. Entries include time, mode, target language for
translations, models, delivery status and final text. Original transcripts and audio are saved by default while history is enabled.
Both can be turned off separately. Audio expires after seven days or 16 MiB. Exported
WAV files are ordinary audio files. History revisions are previews until saved.
You can copy or delete an entry, clear all entries, or stop saving new results.
Closing a result does not delete its saved entry.

**Voice → Personal dictionary** stores terms in a separate local encrypted file.
New terms stay local until approved for cloud use. Existing terms retain prior
permissions. Local correction learning covers all supported apps by default and can be limited to selected apps. Only verified dictations in supported fields qualify, for up to 30
seconds. Suggestions require review. No terminal observation or sync is used.

**Voice → Speech recognition → Recording environment** defaults to Automatic.
The first second of captured audio is classified locally. Repeated matches
select a low-cut filter for office fans (70 Hz), road noise (90 Hz), trains
and metros (110 Hz) or wind (140 Hz). Standard adds no filter. Choose a fixed
preset to skip automatic detection. The choice takes effect on the next recording.
Until detection completes, short clips use the last result for the same audio route
for up to ten minutes, otherwise Standard. The filter applies to previews and
the entire final recognition audio, including saved clips. It cannot isolate
a speaker from announcements or conversations. Turning off local noise suppression disables this feature during normal dictation.

**Voice → Speech recognition → Noise reduction test** records up to 30 seconds.
The recording bypasses Apple Voice Processing, which cannot be toggled retroactively.
Stop to compare the original transcript against the selected low-cut filter using
the same recognizer, language and dictionary. The test starts with your fixed filter
or Train if your usual mode is Automatic or Standard. In Automatic, an unmatched
environment adds no filter. Choose another scene to reuse the same audio.
The low-band RMS values use a 150 Hz low-pass on both recognizer inputs.
This band includes speech, so a lower level does not prove better recognition.
Identical audio skips the second request. Different audio can yield identical text.
Only previously untested filters trigger another transcription. Cloud recognition
uploads the clips and permitted terms to the configured provider and may incur charges.
Clear or close the sheet to discard the clip and results. The test does not change
your daily settings or add to history and usage statistics.

**Local noise suppression and voice detection** is on by default under Voice → Speech recognition, alongside the recording environment and microphone selector.
Apple Voice Processing handles echo cancellation, noise suppression and automatic gain during capture.
For Bluetooth and Bluetooth LE microphones, Keymote uses standard input from the start of
shortcut preparation to avoid extra headset mode changes. This keeps the selected microphone
and local speech detection. Using Bluetooth headphones for playback alone does not change
processing on a built-in or USB microphone.
Unsupported setups fall back to standard capture.
Before upload, Sound Analysis checks the recording locally for speech and whispers. Background-only
detections skip the cloud request. Short recordings under 0.5 seconds, uncertain results and unavailable
classifiers pass through the initial check. In local recognition, both live preview and final
dictation also check isolated “嗯” sounds and punctuation-only results for stronger speech evidence.
For a separate “嗯。” before a sentence, the check covers only the opening half second.
It never trims the recording. A spoken reply can still appear, and a silent result produces
no insertion. Disabling local voice detection disables this extra check.
Music with vocals or nearby conversations may
still be transcribed. Saved audio uses the same signal as the upload.

**Overview (⌘0)** opens by default. Each completed dictation, translation or
edit with a delivery result counts once, including preview-only results.
Attempts without output and assistant conversations do not count. Only
verified insertions count toward the verified share of targeted deliveries.
Manual corrections use verified dictation with a detected correction or
30 seconds of unchanged, observable text. Incomplete observations do not
count. Coverage shows how much verified dictation contributed.

Local metrics keep daily counts, timing histograms and model breakdowns
separate from the rolling 500 performance samples. App counts use bundle
identifiers when history is enabled. No audio or text is stored in these
aggregates. Totals start with the first tracked result after upgrade.
Clear them in advanced voice settings or when clearing history.
Time saved estimates dictation only, using 60 characters per minute until
you adjust or measure your typing speed.

**Input, learning and statistics** includes sound and attenuation options, additional key/mouse bindings,
quality presets and local metrics. Volume reduction is opt-in. Automatic quality, recording sounds, style suggestions, search and local metrics start enabled. Quick skips dictation polishing.
Auto uses the configured enhanced model for edits, translations and dictations
of at least 120 characters. Use **Voice → Assistant settings → Try assistant** to
ask a question or draft text. Press Fn + Space or double tap Siri, then finish with Fn or
a Siri tap. "Google search SwiftUI" opens Google. "Search GitHub for SwiftUI"
lists public repositories. Ask a current question for an OpenAI web answer with
clickable sources and a retrieval time. Explicit browser commands use only a
local list of HTTPS sites. No generated text can launch a command. Choose Google
or Bing for generic browser searches. With the answer card open press Fn, Fn + Space or
Remote Right to follow up in the same conversation. Copy keeps the card open.
Esc or Back during a follow-up restores the last successful answer. To start
a fresh voice conversation, close the answer card with Esc or Back, then use
Fn + Space. The manual assistant has a separate conversation.

**Local commands.** Say “Open Telegram”, “Open Downloads”, “Set volume to 30%”,
“Mute”, “Unmute”, or “Next tab” in the assistant. Chinese commands also work.
Voice uses the selected recognizer. These actions run locally without a
text model or web search. With editable text selected, choose Run or Edit.
The manual assistant accepts app, folder and audio commands with no pasted material.

**Page summaries.** Start a fresh assistant session in a browser and say
“Summarize this page”. Keymote uses Accessibility to read up to 8,000 characters
of static web text and sends them to the configured text model. It does not
record the screen or run a web search for this summary. If the page cannot
be read, select the relevant text and ask “Summarize the selection”.
See the [command guide](docs/assistant-system-actions-plan-zh.md).

Local assistant mode uses installed weights for voice and typed conversations, including recent turns, drafts and supplied material. It does not invoke web search or repository lookup. Switch back to cloud for those features. Switching assistant models ends the conversation. Translation and explicit selection edits still use the cloud text service.

For questions about the current local time or time zone, the assistant reads the Mac clock and time zone after transcription. Asking explicitly to verify the zone online uses the cloud assistant's search setting. The lookup sends the system time zone identifier to verify its UTC offset and omits selections and conversation history. The system setting remains visible if verification fails.

Cloud assistant web search uses the configured OpenAI text model and API key. Supported models
can decide to search during ordinary OpenAI questions. Live lookups can incur
tool and token fees. Other text providers handle ordinary answers and drafting.
Reformatting, summarizing or translating an existing answer uses the selected
text model without search. Web requests can include the current question,
relevant selected material, dates and locations, and bounded conversation
excerpts. Keymote retains up to six recent turns, an extractive summary, the
original task and the current draft in memory until the conversation closes.
Follow-ups do not recapture the active selection. The web request omits the dictionary, cursor context
and saved history. Avoid requesting online analysis of confidential material.
Disable Assistant web search to turn off search and browser commands. Regular
Fn dictation never opens a browser or uses a search tool.
See the [advanced voice validation report](docs/advanced-voice-results-zh.md).

In **Voice → App writing styles**, common installed apps are listed automatically.
Rex, Otty, Codex and Cursor default to AI Coding. Browsers keep site detection.
Search for an app to change its style or tone, reset an override or add other apps.
Changes to writing style do not grant terminal access.
The floating indicator follows the recording, transcription and processing
stages. Dictate naturally, or explicitly ask for a formatted email without a
signature. For editing, select editable text first and describe the change.
If the destination cannot be verified, the preview lets you copy the result
(Return or remote center), retry where available, or dismiss. Keymote does not send the resulting message. Smart voice commits
only the final result.

See [voice acceptance checks](docs/voice-acceptance.md) for verification steps.

## Roadmap

See the [Phase 1 completed summary](docs/phase-1-completed.md) for the shipped
feature set and current boundaries.

The [Phase 2 development plan](docs/phase-2-development-plan.md) tracks broader
work including custom shortcut actions with conflict handling and signed
application updates. Named app profiles are now available.

The [assistant roadmap](docs/assistant-roadmap-zh.md) outlines six proposed
features beyond [multi-turn conversations](docs/assistant-conversation-results-zh.md).
The [Skydive and Freefall research notes](docs/skydive-freefall-research-zh.md)
record options for desktop control. Continuous screen capture and visual automation remain on hold.

## Run and build

Run the commands below from `src/`. See the [project guide](../README.md) for root-level commands.

```sh
swift run Keymote
./scripts/build-app.sh
open dist/Keymote.app
```

Keymote requests Input Monitoring permission to receive paired remote HID
events and Accessibility permission to send configured keyboard actions. Pair
the remote in System Settings before opening Keymote.

### Capture touchpad HID data

Run `swift run Keymote --diagnose-touchpad`, then open **Diagnostics**, perform
each touchpad gesture, and copy the trace. This mode exclusively opens the
remote's matching HID interfaces and records the digitizer (usage page `0x0D`)
interface's raw input reports, including their report ID and bytes. It does not
inject configured actions. The trace is for mapping a physical remote before
adding a gesture handler or event suppression rule.

`build-app.sh` prefers the first local Apple Development identity so macOS
privacy grants stay stable across local rebuilds. Set
`KEYMOTE_SIGNING_IDENTITY` to choose one explicitly. The legacy
`SRI_VIBE_SIGNING_IDENTITY` name remains supported for existing local setups.

To launch automatically after logging in to macOS, move `dist/Keymote.app` to
Applications, open it there, and enable **Settings → General → Launch at login**.
The switch reflects the macOS login-item registration rather than a saved app
preference. If approval is required, use **Open Login Items…** to allow Keymote
in System Settings. Turning the switch off unregisters the login item.

## Siri Remote power button

On A2854, a short tap of Power (Consumer 0x0C / 0x30) sends Command-Q to
the foreground app. Holding Back no longer quits the app. Change these actions
in Mappings. Power hold and double tap are unassigned
by default. macOS may separately handle Power as a lock or sleep request.
Keymote does not change system power settings.

## Diagnose remote input

For safe hardware calibration, run:

```sh
open dist/Keymote.app --args --diagnose-input
```

Diagnostic mode logs recognized button presses and never sends actions to
another app.

### Xiaomi MIRC setup

Select the connected MIRC in **Device**, then open **Mappings**. Its schematic
layout includes direction/OK, Back, Home, Menu, volume, voice, power and TV keys.
All thirteen buttons have built-in assignments verified on physical hardware
(firmware 2671). To recalibrate, choose a button and click **Learn key**, then
briefly press and release the physical button within 15 seconds.
Learned assignments override built-in codes and persist across restarts
and are shared by MIRC devices of this model. Relearning a code replaces its
previous button assignment. Buttons without Bluetooth keyboard reports cannot
be learned; vendor audio reports are recorded only in diagnostic mode.

Direction/OK/Back and volume taps have navigation/system-volume defaults; the
voice key uses existing Mac-microphone transcription when enabled. Other keys,
double taps and holds start with no action. MIRC profiles inherit tap mappings
from the MIRC Default profile. Apple profiles and mappings remain separate.
Voice input does not capture the MIRC's built-in microphone.

Button timing defaults to a 400 ms hold threshold and a 200 ms double-tap
window. Buttons with no resolved double-tap action fire a single tap immediately
on release; mapped double taps wait for the second press. Gesture deadlines are
checked every 16 ms, including during UI tracking. Existing 600/300 ms defaults
upgrade once; other custom timing values are preserved.

Only the selected remote is opened for input. Where macOS denies exclusive
access to the MIRC keyboard interface, Keymote reads raw reports and temporarily
suppresses native keyboard output on that specific device service using
[Apple's UserKeyMapping API](https://developer.apple.com/library/archive/technotes/tn2450/).
Other keyboards are unaffected. Previous service mappings are restored on device
switch, disconnect or normal exit. If Keymote is forcibly terminated, reopen it
to restore the saved mapping, or disconnect the remote. Changes subsequently
made by another app are preserved. If device isolation cannot be established,
Keymote reports the error and does not execute MIRC mappings.

`--diagnose-input` now records selected-device HID values and raw reports,
including unrecognized MIRC codes, while sending no configured actions. Raw
capture is bounded; use **Reconnect** to start another capture. Use short presses
first to identify the keys, then verify double taps, holds and reconnect behavior.

Verified MIRC report 1 keyboard usages (page `0x07`), captured 2026-10-15:

| Button | Usage | Button | Usage |
| --- | --- | --- | --- |
| Up | `0x52` | Down | `0x51` |
| Left | `0x50` | Right | `0x4F` |
| OK | `0x28` | Back | `0xF1` |
| Home | `0x4A` | Menu | `0x65` |
| Volume + | `0x80` | Volume − | `0x81` |
| Voice | `0x3E` | Power | `0x66` |
| TV | `0x35` | | |

Reports contain three 16-bit little-endian array entries; the captured device
places the code in the second entry. An all-zero keyboard payload releases all
keys. Vendor reports 6–8 are excluded from button decoding.

The MIRC TV key is configurable in both the interactive layout and form list.
It starts with no action; non-default profiles inherit its tap assignment from
the MIRC Default profile. Existing configurations receive missing TV gesture
bindings without changing any saved assignments.

### KeymoteDotMatrix

[SwiftUI implementation](Sources/KeymoteDotMatrix/DotMatrix.swift) · [Design reference](https://www.assistant-ui.com/design/components/dot-matrix)

Link the standalone Swift package product `KeymoteDotMatrix` to a macOS 15+ target. No web runtime is required.

```swift
import SwiftUI
import KeymoteDotMatrix

struct AssistantStatus: View {
    let searching: Bool
    var body: some View {
        DotMatrix(searching ? .searching : .thinking, size: 18,
                  label: searching ? "Searching" : "Thinking")
    }
}
```

Use `DotMatrixState.allCases` to enumerate the 20 patterns. Listening and speaking optionally accept five normalized levels from 0 to 1. Recording uses the original ten-bar microphone waveform. The gallery shows the built-in loop. Omit the label when adjacent text already describes the state. Reduce Motion uses static glyphs. The overlay shows a search sweep for explicit web queries and a thinking wave for general model requests that may use tools internally.

## Native speech regression tests

Use `make client` for a development run with the helpers, or `make build-client` for a signed app. See [runtime sources and build notes](Vendor/ASR/README.md). The optional regression test expects 0-0 through 0-13, 1-0 through 1-13 and 2-2 through 2-13 as WAV files, the two TinyASR gzip files at the corpus root, and Q5_K.gguf, model.int8.onnx and tokens.txt in its compare subfolder. Run from src, setting ASR_CORPUS to that directory. Omit ASR_METAL on a CPU-only machine.

```sh
ASR_HELPERS="$PWD/dist/Keymote.app/Contents/Helpers" ASR_METAL=1 swift test --filter RecognitionTests
```


### Local language engine

The Apple Silicon build downloads the pinned llama.cpp b13833 XCFramework once, checks its SHA-256 digest, and embeds its arm64 slice and license. The signed helper uses pipes and has no listening socket. The context budget is 8,192 tokens. Large inputs may require splitting. See [local text processing validation](docs/local-text-validation.md).

### App profile icons

The button mapping sidebar loads the eight preset PNGs from `Resources/ProfileIcons`.
The build copies them into the app before signing. No icon downloads run during
build or launch. Use the profile raw value as the filename when updating an icon.

- [Ghostty](https://github.com/ghostty-org/ghostty/tree/main/macos/Assets.xcassets/AppIconImage.imageset) uses the official 256 px macOS image.
- [kitty](https://github.com/kovidgoyal/kitty/blob/master/logo/kitty.icns) uses the 128 px image from the official icon set.
- Terminal, Chrome, Microsoft Edge, ChatGPT, Otty and Rex use the 128 px images extracted from their macOS app bundles with iconutil.

Custom profiles use the associated app's bundle identifier. If there is no matching
preset or installed application, the sidebar displays the profile's default symbol.

The Developer tools menu in Create profile offers nine additional apps without
changing existing mappings. Each PNG uses its macOS bundle identifier as the filename.
VS Code, Cursor, Xcode, Android Studio, TablePlus and Claude use icons from their
macOS bundles. The other assets come from the official repositories for
[Zed](https://github.com/zed-industries/zed/blob/main/crates/zed/resources/app-icon.png),
[iTerm2](https://github.com/gnachman/iTerm2/blob/master/images/AppIcon/release.png)
and [GitHub Desktop](https://github.com/desktop/desktop/blob/development/app/static/logos/prod/icon-logo-legacy.icns).
