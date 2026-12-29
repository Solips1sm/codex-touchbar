# Codex Touch Bar

I built this for the moment when one Codex chat is running tests, another has a question and I’m halfway through a prompt in a third. On a MacBook Pro with a Touch Bar, I can see all three, switch threads and dictate the next prompt without opening the sidebar.

[![Codex Touch Bar with five chats, status indicators, microphone and send controls](hero.png)](demo.mp4)

[Watch the 20 second silent demo](demo.mp4). The demo uses native AppKit renders with example conversations and microphone levels. The waiting animations and idle reminder are accelerated.

## What each control does

Choose **Projects**, **Active** or **Recent** the first time you open the bar. The bar remembers your choice. Tap the leftmost icon to open Dot in Codex. Hold it to switch lists. Active and Recent cover the past 24 hours. Use Projects to find older chats.

Five chat titles fit at once. Swipe for older threads and tap a title to open it in Codex. Bold text indicates the current conversation when its title matches uniquely.

Hold a conversation for about half a second to open its Touch Bar menu. **Pin** moves it to the front of each list where it already belongs. Pins stay in the order you added them. Hold it again and tap **Unpin** to restore the usual order.

Hold a project or conversation to choose **Icon** or **Short name**. The name field opens on your Mac. Save a blank name to restore the original title. **Reset** clears the name and icon and keeps the pin. The helper stores these choices locally by ID. It leaves your Codex sidebar unchanged.

A **hollow circle** marks a running turn. A **green question mark** marks a pending question. Answering a card clears that card. A new prompt supersedes earlier asynchronous questions, and ending a turn clears its questions. A **solid dot** in your Mac’s accent color marks a completed response you have not read. Open the chat to clear it. Questions come first, then unread responses. Pins keep their order within each group.

Only the first marker turns into an arrow pointing to the next chat. It pulses at two minutes. At two and a half minutes, pixels flicker in place across the first chat and spread above and below its neighbors. The pulse strengthens at four minutes. At six minutes, the title shimmers and the trails reach half the chat strip. Turn on Reduce Motion to keep the bar still.

Between 1 PM and 8 PM local time, the keyboard backlight on your MacBook briefly dims and returns every 1.35 seconds after four minutes without a submitted prompt when no open chat is running or waiting and dictation is available. The lid must be open and both the display and keyboard must already be lit. Reduce Motion disables this effect. The helper uses the private CoreBrightness framework.

After eight minutes without a message from you, **WORK!** appears in the Dot button if no open chat is running or waiting for an answer. It pulses four times per second. You can still tap it to open Dot.

Tap the **microphone** to start Codex Dictate. When Codex asks a question, the helper presses the answer field’s own Dictate button through Accessibility. If it cannot identify one answer button, it leaves both drafts alone. Tap the **red waveform** to finish into the draft. Tap the **arrow while recording** to use Transcribe and send. This can submit immediately. Codex decides whether to send or queue. Outside a recording the arrow requires an explicit Queue control.

A short underline marks a thread that is opening. Three dots on the microphone mean a start is pending. Wait for the waveform before speaking. An amber warning means the helper could not confirm recording within three seconds. Check Codex before trying again, since the shortcut toggles recording.

Tap **Control Center** on the right for brightness, volume, mute and the expanded Control Strip. Tap the X to return to your chats. Switching apps restores the usual Touch Bar.

## Install from source

Use a MacBook Pro with a physical Touch Bar, macOS 13 or later, Xcode Command Line Tools and the Codex desktop app. Open Codex and create a local chat first. The current integration expects English control labels and the local files described below.

If you don’t have the developer tools, run `xcode-select --install` and wait for installation to finish. Then run these commands in Terminal.

```sh
git clone https://github.com/Solips1sm/codex-touchbar.git
cd codex-touchbar
./Scripts/install.sh
```

The script compiles the app, signs it locally and installs it at `~/Applications/Codex Touch Bar.app`. A user LaunchAgent starts it immediately and at login. It runs in the background without a Dock icon. No administrator password, Python environment or API key is required by the helper.

In **System Settings → Privacy & Security → Accessibility**, add the installed Codex Touch Bar app and enable it. This lets the helper inspect the foreground Codex window and press its buttons through Accessibility. The first recording may also prompt for **Microphone** access. Grant it for live levels from your Mac’s default input. If the bars stay flat after granting access, finish into the draft and start another recording. Codex needs its own microphone permission.

## Check the installation

Bring Codex to the foreground. Open Recent, switch to another thread and confirm the title in Codex. Try dictating into an empty draft. Tap the waveform to stop and check that the words appear without sending. Only use the arrow when you intend to submit.

If the bar stays empty, check that Codex has local conversations, the Touch Bar is showing app controls and no other Touch Bar replacement is taking over. If the microphone stays disabled, check Accessibility and close any modal dialog. Multiple ambiguous composers can disable an action. Rebuilding with a local signature may require removing and adding the app again in Accessibility.

To check the login service or restart it after a permissions change, use Terminal.

```sh
launchctl print "gui/$(id -u)/io.github.solips1sm.codex-touchbar"
launchctl kickstart -k "gui/$(id -u)/io.github.solips1sm.codex-touchbar"
```

## Update or remove

From the cloned repository, run `git pull --ff-only` and `./Scripts/install.sh` to update. Run `./Scripts/uninstall.sh` to stop the helper and remove its login agent and installed app. The saved list preference remains. To clear it, run `defaults delete io.github.solips1sm.codex-touchbar LastList`.

## How it interacts with Codex

Selecting a thread opens its `codex://threads/` link. The helper does not click a sidebar row. The Touch Bar itself uses a fixed 1004 by 30 point layout. A narrower available strip may clip controls.

The helper prepares the Dictate button while Codex is active and checks the window, button and question state again on tap. An expired or changed target triggers a fresh lookup. Queue and send always use a fresh lookup. For ordinary composer Dictate and Stop dictation it sends the default inline dictation shortcut, Command Shift D, directly to the Codex process. If the local keybindings file indicates a remap, it uses the Accessibility press action instead. Transcribe and send and Queue always use Accessibility. It never moves the pointer or retries with a mouse click. Codex can acknowledge an action without completing it. Check the recording indicator or queue before trying again.

An ambiguous composer or a change to control labels can disable actions. Question routing also depends on Codex’s current interface structure. Mixed display scales, external monitors and other Touch Bar widths have not been verified.

## Privacy and compatibility

The helper reads `~/.codex/.codex-global-state.json`, `~/.codex/state_5.sqlite` and local session logs. Those files can contain private prompts and answers. The status reader examines turn and question events locally. Titles are visible on the Touch Bar. The level meter processes microphone buffers in memory and does not save audio. The helper has no analytics or transcription service. Codex handles transcription and submitted prompts under its own settings.

This is an independent experimental project. It uses private macOS Touch Bar APIs, Codex deep links, accessibility labels and an undocumented local database schema. Updates to macOS or Codex can break these integrations. The source build is locally signed and not notarized. It is unaffiliated with Apple and OpenAI.

## Development

Run `./build.sh` to build and verify the signature without installing. The result is `build/Codex Touch Bar.app`. Set `CODE_SIGN_IDENTITY` to use a local signing identity.

[VoiceBar.m](../Sources/VoiceBar.m) lays out the scrubber and opens threads. [BarCatalog.m](../Sources/BarCatalog.m) reads local projects and turn events. [Controls.m](../Sources/Controls.m) resolves the native buttons. [Meter.m](../Sources/Meter.m) computes microphone levels. [BarSystem.m](../Sources/BarSystem.m) owns the sliders.

The initial standalone release was compiled and signature checked. The original integrated version ran on physical hardware. The standalone voice controls still need validation on a clean Mac. If you report a problem, include macOS and Codex versions and the affected control. Please keep private session logs and chat titles out of public issues.

[MIT license](../LICENSE)
