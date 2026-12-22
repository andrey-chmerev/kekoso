<div align="center">
  <img src="Kekoso/Kekoso/Assets.xcassets/AppIcon.appiconset/icon_128x128.png" width="92" height="92" alt="">
  <h1>Kekoso</h1>
  <p><strong>Dictate into any app, record calls and turn media into text on your Mac.</strong></p>
  <p>Apple silicon &nbsp;·&nbsp; macOS 14.4 or later &nbsp;·&nbsp; MIT</p>
  <p>
    <a href="https://kekoso.app/download?from=github"><strong>Download for Mac</strong></a>
    &nbsp; · &nbsp; <a href="#build-from-source">Build from source</a>
    &nbsp; · &nbsp; <a href="#connect-an-assistant">MCP setup</a>
  </p>
</div>

<p align="center">
  <img src="screenshots/recordings.webp" width="740" alt="Kekoso separates a call into turns for Maya, Leon and you. Two voices are saved on this Mac.">
</p>

**Kekoso 2.0.1** is free and open source. [Download the disk image](https://kekoso.app/download?from=github), open it and drag Kekoso into Applications. Existing users can choose **Configuration → Check for Updates**.

## Your first dictation

1. Open Kekoso and choose a speech model. Allow microphone access to record and Accessibility access to paste text at the cursor.
2. Pick a shortcut in **Configuration**. Start with **Original** to keep AI editing off.
3. Click in Notes, hold the shortcut and speak. Release to paste. In toggle mode, press once to start and again to finish.

After the model downloads, you can dictate offline. Add a rule in **Vocabulary** to fix recurring mistakes in names or project terms.

## One shortcut, different results

Say *“hey maya um can you check the captions before we publish the video on friday”* and choose how a profile should edit it.

| App | Example result |
| --- | --- |
| Messages | Maya, can you check the captions before we publish the video on Friday? |
| Notes | Friday video · Maya to review captions before publication. |
| Mail | Hi Maya, could you review the captions before we publish Friday’s video? Thanks! |

In **Dictation modes**, give each profile a prompt, model and optional shortcut. A shortcut for a specific profile takes priority. With the main shortcut, Kekoso checks which app was active when you started and falls back to your default profile.

<div align="center">
  <a href="screenshots/modes.webp"><img src="screenshots/modes.webp" width="49%" alt="Message profile with a model, reasoning effort and instructions"></a>
  <a href="screenshots/transcribe.webp"><img src="screenshots/transcribe.webp" width="49%" alt="Transcribe accepts files, YouTube links and a watched folder"></a>
</div>

## Calls, files and subtitles

- **Record a conversation.** Ask everyone for permission first. Kekoso captures your microphone and system audio separately. Headphones help keep the other side out of your microphone.
- **Remember a voice.** Review the speaker labels, give a speaker a name and choose whether to save their voice on this Mac. Check suggested matches on later calls. You can forget a voice in **Recordings**.
- **Transcribe a batch.** Drop audio or video into **Transcribe**, paste a YouTube link or watch a folder for new files. Review the transcript and export plain text, SRT or WebVTT subtitles.
- **Import WebM, MKV, AVI, FLAC, WMA and OGV.** The bundled FFmpeg helper reads the first audio track locally. Kekoso uses a temporary mono WAV for transcription and speaker separation, keeping your original file intact. Some codecs inside these containers may be unsupported.

## Connect an assistant

**Start with AI** gives you a setup prompt to paste into a chat. To let Claude Code, Codex or another MCP client change settings, open **MCP**, enable **Expose tools to agents**, install the client entry and restart the client. Try this request first.

> Use `capabilities_get` and `kekoso_guide` to check what Kekoso supports. Suggest a short message profile for chat and a separate one for email. Show me both prompts before changing anything. Leave my history and recordings alone.

<details>
<summary>See MCP permissions and manual setup</summary>

<p align="center">
  <img src="screenshots/mcp.webp" width="680" alt="Separate MCP controls for setup, history, speakers, dictation profiles and integrations">
</p>

For a local stdio client, point it at the helper inside the app you built or installed. For a standard installation the executable is `/Applications/Kekoso.app/Contents/MacOS/kekoso-mcp`. It takes no arguments. A source build needs a team signature for MCP.

</details>

### What stays on your Mac?

Speech recognition and speaker separation run locally. Choose **Original** for dictation without an AI editor, or connect **oMLX** for local text editing.

Cloud profiles can send your prompt and transcript to the provider you choose. Connect OpenRouter in **Integrations**, or sign in to Codex CLI or Claude Code CLI and check the connection there. Model downloads, updates and YouTube links use the network. A connected MCP client receives tool results according to the permissions you grant. Enter credentials in the app or the provider's sign-in flow.

## Build from source

On an Apple silicon Mac, install Xcode and run the following from the repository root. The first command downloads the pinned FFmpeg source, verifies its SHA-256 checksum and builds a standalone audio decoder without network protocols. Run it once per checkout and again when the build script changes.

```sh
sh Kekoso/FFmpeg/build.sh
open Kekoso/Kekoso.xcodeproj
```

Select the **Kekoso** scheme, choose **My Mac**, wait for Swift packages to resolve and press **⌘R**. The Debug build runs as **Kekoso Debug** with its own permissions and speech model storage.

<details>
<summary>Enable MCP in a developer build</summary>

For MCP, sign the app and its helper with the same Apple development team. Add your Apple account in Xcode and create `Kekoso/Signing.local.xcconfig` with these settings. Replace the sample ID with your ten-character Team ID.

```xcconfig
DEVELOPMENT_TEAM = ABC1234XYZ
CODE_SIGN_IDENTITY = Apple Development
```

Git ignores this local file. Rebuild the app and update your MCP client entry to use the helper in that build. A local build without a team signature can run, but it rejects MCP connections.

</details>

<details>
<summary>Build and run the MCP socket tests</summary>

Configure signing as described above before running the live socket tests.

```sh
xcodebuild -project Kekoso/Kekoso.xcodeproj -scheme Kekoso \
  -destination 'platform=macOS' -only-testing:KekosoTests/MCPSocketServerTests test
```

</details>

## Contributing

For a bug report, include the macOS version, Mac chip, speech model and steps to reproduce it with a made-up example. Keep private recordings, transcripts and credentials out of issues and pull requests.

Kekoso’s source code is available under the [MIT License](LICENSE). Third-party libraries, model weights and trademarks remain subject to their own terms.

The standalone [FFmpeg 8.1.2 helper](https://ffmpeg.org/releases/ffmpeg-8.1.2.tar.xz) is built from unmodified source under LGPL 2.1 or later. See [the build script](Kekoso/FFmpeg/build.sh) for configuration and `Contents/Resources/FFmpeg-LICENSE.txt` in the built app for the license.

---

<div align="center">
  <img src="Kekoso/Kekoso/Assets.xcassets/AuthorPortrait.imageset/andrey-chmerev.jpg" width="56" alt="">
  <p>Created by <strong>Andrey Chmerev</strong></p>
  <p>
    <a href="https://github.com/andrey-chmerev">GitHub</a>
    &nbsp; · &nbsp; <a href="https://www.youtube.com/@andrey.chmerev">YouTube</a>
    &nbsp; · &nbsp; <a href="https://x.com/a_chmerev">X</a>
  </p>
</div>
