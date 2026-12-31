# Friday

A voice assistant for your Mac. Hold a key, ask something, and a calm British butler answers. Claude does the thinking. Hearing you and speaking back both happen on your Mac.

This is stage 1: talking. Friday can't control your Mac yet.

## Install

You need a Mac with an Apple chip, macOS 26 or later, and a paid Claude plan.

1. [Download Friday](https://github.com/blitzzcreate/customskydive/releases/download/preview/Friday.dmg) and open the file.
2. Drag Friday into Applications.
3. Open Friday from Applications. macOS will say it can't verify it, because this test version isn't registered with Apple. Click **Done**.
4. Go to System Settings > Privacy & Security, scroll down, and click **Open Anyway** next to Friday.

Friday walks you through the rest. It thinks with Claude Code, so it offers to install that and sign you in. Then macOS asks for two permissions:

- **Microphone**, so Friday can hear you.
- **Accessibility**, so holding Right Option works in every app. You can click the orb to talk without it.

The first launch downloads the voice, so give it a few minutes. To update, download Friday again and replace the old one.

After an update, macOS may stop recognizing Friday under Accessibility. If Right Option stops working, remove Friday from that list with the minus button, then open Friday again.

## Using it

| Do this | What happens |
|---|---|
| Hold Right Option, talk, let go | Friday answers |
| Just keep talking after an answer | Friday is still listening, for up to a minute of quiet |
| Say "that's good" or "Okay Friday, that's all" | Ends the chat (only while the orb is blue) |
| Press Escape or click the orb | Stops whatever Friday is doing |
| Click the orb when it's idle | Starts listening without the keyboard |

The menu bar icon has typing, voices, muting, your name and Open at Login. Friday needs to be running to hear you, but it has no window to keep open.

Orb colors: blue is listening, purple is thinking, gold is talking, and red-orange means something went wrong.

## Privacy

- The microphone is on only while the orb is blue.
- What you say goes to Claude as text. Audio stays on your Mac.
- Friday uses your Claude Code sign-in and never sees it. It ignores API keys, so it can't run up a separate bill.
- Web search is the only tool Claude has here. It can't open files or run commands.
- Conversations aren't saved. Friday forgets when you quit.

Running it on your own Claude plan is meant for personal use. If you share the app with other people, switch it to the Claude API.

## Working on it

`Sources/FridayCore` holds the logic, and runs anywhere Swift does. `Sources/Friday` is the Mac app.

```bash
swift test
```

To build and install your own changes, you need Xcode 26 or later:

```bash
./scripts/build-app.sh --install
```

If you have a free Apple Development certificate in Xcode, macOS keeps Friday's permissions between builds.

To check the voice, speech recognition and orb without talking:

```bash
build/Friday.app/Contents/MacOS/Friday --self-test /tmp
```

## Credits

[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) runs the voices: [Paradee](https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.3) and [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M), both Apache 2.0.
