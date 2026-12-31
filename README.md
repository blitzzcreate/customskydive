# Friday

A voice assistant for your Mac. Hold a key, ask something, and a calm British butler answers. Claude does the thinking. Hearing you and speaking back both happen on your Mac.

This is stage 1: talking. Friday can't control your Mac yet.

## What you need

- A Mac with an Apple chip and macOS 26 or later
- [Xcode](https://apps.apple.com/app/xcode/id497799835) 26 or later, opened once so it finishes installing
- [Claude Code](https://code.claude.com/docs/en/setup), signed in with your Claude plan. Run `claude` in Terminal to check.

## Install

```bash
./scripts/build-app.sh --install
```

This builds Friday, puts it in Applications and opens it. The first launch downloads the voice, so give it a few minutes.

macOS will ask for two permissions:

- **Microphone**, so Friday can hear you.
- **Accessibility**, so holding Right Option works in every app. You can click the orb to talk without it.

If Accessibility keeps asking after you rebuild, add your Apple Account in Xcode under Settings > Accounts and create an Apple Development certificate. It's free.

## Using it

| Do this | What happens |
|---|---|
| Hold Right Option, talk, let go | Friday answers |
| Just keep talking after an answer | Friday is still listening, for up to a minute of quiet |
| Say "that's good" or "Okay Friday, that's all" | Ends the chat (only while the orb is blue) |
| Press Escape or click the orb | Stops whatever Friday is doing |
| Click the orb when it's idle | Starts listening without the keyboard |

The menu bar icon has typing, voices, muting and your name.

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

To check the voice, speech recognition and orb without talking:

```bash
build/Friday.app/Contents/MacOS/Friday --self-test /tmp
```

## Credits

[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) runs the voices: [Paradee](https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.3) and [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M), both Apache 2.0.
